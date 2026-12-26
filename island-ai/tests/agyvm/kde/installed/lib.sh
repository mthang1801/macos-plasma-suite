# shellcheck shell=bash
# What the steps of the trial share. Sourced by session.sh in the guest, and by
# rehearse.sh with stand-ins for every tool.
# shellcheck disable=SC2034  # N and WHY are read by run_step

R=${R:-/run/island}
REPO=$HOME/macos-plasma-suite
SETUP=$REPO/scripts/setup-island-ai.sh
T=$HOME/island-trial # evidence, and what a second boot needs
TRIAL=${TRIAL:-$R/bin/trial}
UNIT=macos-island-ai.service
SHELL_UNIT=plasma-plasmashell.service
BUS=com.macosglass.IslandAI1
DATA=$HOME/.local/share
STATE=$HOME/.local/state/island-ai
UI=$DATA/plasma/plasmoids/com.macosglass.island/contents/ui
AGY=$HOME/.local/bin/agy
CONSOLE=${CONSOLE:-/dev/ttyS0}
ART=${ART:-/dev/virtio-ports/island.art}
FILLER=$HOME/island-filler
# What setup says, outside the disk that a step fills.
SETUP_OUT=${XDG_RUNTIME_DIR:-$HOME}/island-setup.out
UPSTREAM_IF=island0 UPSTREAM_ADDR=93.184.216.34 # as root.sh sets them up
# A link that is down still answers on its address: the address goes.
net_down() { sudo ip addr del "$UPSTREAM_ADDR/32" dev "$UPSTREAM_IF"; }
net_up() { sudo ip addr replace "$UPSTREAM_ADDR/32" dev "$UPSTREAM_IF"; }

# ---- result lines ----

emit() { printf '%s\n' "$*" >>"$CONSOLE"; }
note() { emit "ISLAND_NOTE $*"; }
log() { printf '%s %s\n' "$(date +%T.%3N)" "$*" >>"$T/session.log"; }

# A step sets N to the number it measured and returns non-zero with WHY set.
N=- WHY=-
fail() {
    WHY=${1//[^A-Za-z0-9_.:=-]/_}
    return 1
}

run_step() { # group step
    local name=$1.$2 function=step_$1_${2//[-.]/_} result=PASS
    N=- WHY=- STEP_START=$(date +%s)
    log "== $name"
    if ! declare -F "$function" >/dev/null; then
        result=FAIL WHY=no-function
    else
        "$function" >>"$T/session.log" 2>&1 || {
            result=FAIL
            [[ $WHY != - ]] || WHY=unexplained
        }
    fi
    emit "ISLAND_STEP $name $result n=$N why=$WHY"
    cp -- "$SETUP_OUT" "$T/setup.out" 2>/dev/null
    [[ $result == PASS ]] || evidence "$name"
}

# run_group GROUP STAGE [STEP...]: the steps of steps.list, or those named, and
# always the group's "install".
run_group() {
    local group=$1 stage=$2 g s step
    shift 2
    while read -r g s step; do
        [[ -n $g && $g == "$group" && $s == "$stage" ]] || continue
        if (($#)) && [[ $step != install && $step != qml-errors ]] && [[ " $* " != *" $step "* ]]; then continue; fi
        [[ $step == new-login ]] || tidy >>"$T/session.log" 2>&1
        run_step "$group" "$step"
    done < <(grep -v '^#' "$R/steps.list")
}

# Between steps: nothing of the last one is left in the way.
tidy() {
    rm -f -- "$FILLER" "$FILLER".*
    net_up
    systemctl --user unmask --runtime "$UNIT"
    systemctl --user unmask "$UNIT"
    [[ ! -f $HOME/.config/systemd/user/$UNIT ]] ||
        { rm -f -- "$HOME/.config/systemd/user/$UNIT"; systemctl --user daemon-reload; }
    # A step that left no Plasma has failed for it; the next one gets it back.
    systemctl --user is-active --quiet "$SHELL_UNIT" ||
        { note "Plasma was not running before the next step; started again"; plasma start && shell_back; }
    # A step of the wallet or of signing in may have stopped half way.
    pkill -x ksecretprompter
    pkill -f 'konsole .*login'
    [[ ${WALLET:-} != kwallet || $("$TRIAL" secret status) == unlocked ]] || "$TRIAL" secret unlock
    [[ ${WALLET:-none} == none ]] || "$TRIAL" secret store
    # The next step starts from the conversation, with the Island closed.
    ! state_is '.history == true' || ui click name=aiHeaderBack
    ui close
}

evidence() { # name of the step
    local to=$T/fail/$1
    mkdir -p "$to"
    ui state >"$to/state.json" 2>&1
    journalctl --user -b --since "@${STEP_START:-0}" -o short-precise --no-pager 2>&1 | tail -n 3000 >"$to/journal.log"
    journalctl --user -b -u "$UNIT" -o short-precise --no-pager 2>&1 | tail -n 500 >"$to/helper.log"
    journalctl --user -b -u plasma-plasmashell.service -o cat --no-pager 2>&1 | grep -E 'qml|QML|Error' | tail -n 300 >"$to/qml.log"
    systemctl --user list-units --all --no-pager '*island*' >"$to/units.txt" 2>&1
    ps -eo pid,ppid,pgid,sid,etimes,rss,args >"$to/ps.txt" 2>&1
    cp "$STATE/installed" "$STATE/agy.check" "$HOME/ksecretd.log" "$to/" 2>/dev/null
    picture "$to/screen.png"
    ship "fail/$1"
}

picture() { # file
    mkdir -p "$(dirname "$1")"
    timeout 20 spectacle -b -n -f -o "$1" >/dev/null 2>&1 && [[ -s $1 ]]
}

# Sends a part of $T to the host, one tar stream after another.
ship() {
    [[ -w $ART ]] || return 0
    tar -C "$T" -cf - "$@" >>"$ART" 2>/dev/null
}

# ---- waiting ----

# wait_for SECONDS COMMAND...: until it succeeds. rehearse.sh sets WAIT_LIMIT.
wait_for() {
    local end=$((SECONDS + ${WAIT_LIMIT:-$1}))
    shift
    while ! "$@"; do
        ((SECONDS < end)) || return 1
        sleep 0.3
    done
}

nap() { sleep "${NAP:-$1}"; }

# ---- the tab, through the driver ----

ui() { "$TRIAL" ui "$@" 2>>"$T/session.log"; }
# Retried: a button is off, or not yet there, for a moment.
ui_soon() { wait_for 10 ui_quiet "$@"; }
ui_quiet() { ui "$@" >/dev/null; }

# state_is JQ: the tab's state passes the filter.
state_is() { ui state | jq -e "$1" >/dev/null 2>&1; }
state_of() { ui state | jq -r "$1" 2>/dev/null; }
counted() { ui count "needle=$1" | jq -r '.count // 0' 2>/dev/null; }
count_is() { [[ $(counted "$1") == "$2" ]]; }

driver_there() { state_is '.island == true'; }
open_tab() {
    ui_soon open || return 1
    wait_for 20 state_is '.expanded and .tab and .shown'
}
close_tab() {
    ui_soon close || return 1
    wait_for 10 state_is '.expanded == false'
}
open_ready() { open_tab && wait_for 40 state_is '.phase == "ready"'; }

send() { # text
    wait_for 20 ui_quiet type "text=$1" || return 1
    nap 0.3
    ui_soon click name=aiSend
}

# A second prompt may have no visible reply.
received_once() {
    awk -v tag="$1" -v turn="$2" '$1 == tag {n++; if (FNR != turn) bad=1}
        END {exit (n != 1 || bad)}' "$STATE"/cli/.gemini/island/conversations/*.db
}
answered() { # tag, seconds, turn, optional driver
    wait_for "$2" answer_in "$1" "${3:-1}" "${4:-}" && received_once "$1" "${3:-1}"
}
answer_in() {
    local target=()
    [[ -z ${3:-} ]] || target=(--on "$3")
    ui "${target[@]}" answer "tag=$1" | jq -e --argjson n "${2:-1}" '
        .heads == 1 and .ends == 1 and .turn == $n and .ordered and .live == 0' >/dev/null &&
        ui "${target[@]}" state | jq -e '.phase == "ready"' >/dev/null
}
begun() {
    ui answer "tag=$1" | jq -e --argjson n "${2:-1}" '
        .heads + .live == 1 and .turn == $n' >/dev/null && received_once "$1" "${2:-1}"
}

ask() { # tag [directives]: a new question, answered
    open_ready || return 1
    send "$1 ${2:-}" || return 1
    answered "$1" "${3:-45}"
}

new_chat() {
    open_ready || return 1
    ui_soon click name=aiHeaderNew || return 1
    wait_for 10 state_is '.chat == ""'
}

# ---- the helper and the CLI ----

helper_pid() { systemctl --user show -p MainPID --value "$UNIT" 2>/dev/null; }
helper_runs() { [[ $(helper_pid) =~ ^[1-9][0-9]*$ ]]; }
helper_stopped() { ! helper_runs; }
stop_helper() {
    systemctl --user stop "$UNIT"
    wait_for 20 helper_stopped
}
cli_pids() { pgrep -f -- 'acp --app-data-dir=island' || true; }
cli_gone() { [[ -z $(cli_pids) ]]; }
run_gone() { cli_gone && ! pgrep -f -- 'island-ai worker|xdg-dbus-proxy --fd=' >/dev/null; }
# Match each expected transport failure to one action and one helper.
expect_transport() {
    local owner at
    owner=$(helper_pid) && [[ $owner =~ ^[1-9][0-9]*$ ]] && at=$(date +%T.%6N) &&
        echo "$owner $at $1" >>"$XDG_RUNTIME_DIR/trial-transports"
}

# A crash for the recovery timing. Only slow tests an idle release.
end_run() {
    local worker
    worker=$(pgrep -f -- '^/island-ai worker run( |$)') && [[ $worker =~ ^[1-9][0-9]*$ ]] &&
        expect_transport end_run && kill "$worker" && wait_for 15 run_gone
}
helper_processes() { pgrep -f -- 'bin/island-ai (serve|worker)' || true; }
helper_log() { journalctl --user -b --since "@${1:-$STEP_START}" -u "$UNIT" -o cat --no-pager; }
notifications() { "$TRIAL" notified; }
notified() { notifications | jq -er 'length'; }
one_notification() {
    [[ $1 =~ ^[0-9]+$ ]] && notifications | jq -e --argjson from "$1" '
        .[$from:] == [{"summary":"Gemini đã trả lời xong","body":""}]' >/dev/null
}
more_notified_than() { (($(notified) > $1)); }

activatable() {
    busctl --user --json=short call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ListActivatableNames 2>/dev/null |
        jq -e --arg name "$BUS" '.data[0] | index($name) != null' >/dev/null
}

now_ms() { date +%s%3N; }

# ---- setup ----

# setup [ARG...]: the real script, its output kept; answers yes, restarts Plasma.
# shellcheck disable=SC2120
setup() {
    local code
    timeout 300 "$SETUP" --yes "$@" >"$SETUP_OUT" 2>&1
    code=$?
    cat "$SETUP_OUT"
    return $code
}
said() { grep -qF -- "$1" "$SETUP_OUT"; }
setup_on() { "$SETUP" --status 2>/dev/null | grep -q '^Island AI: on'; }
# plasma start|restart, for the steps' own needs. systemd counts the starts and
# refuses the fourth within a minute, which leaves no Plasma: the count goes first.
plasma() {
    systemctl --user reset-failed "$SHELL_UNIT"
    systemctl --user "$1" "$SHELL_UNIT"
}
shell_up() { systemctl --user is-active --quiet plasma-plasmashell.service && driver_there; }
# Setup restarts Plasma: the next step waits for the panel to be back.
shell_back() { nap 2 && wait_for 60 shell_up; }

ensure_on() {
    setup_on && return 0
    setup && shell_back
}

# The tab works: opened, and a question answered.
works() { # tag
    shell_back && new_chat && ask "$1"
}

# ---- what every group ends with ----

save_journal() {
    journalctl --user -b -o short-precise --no-pager >"$T/journal.log" && [[ -s $T/journal.log ]]
}

check_qml() {
    local names report=$T/qml-errors.log
    [[ -s $REPO/island-ai/ui/files.txt ]] || { fail no-file-list; return 1; }
    names=$(paste -sd'|' <"$REPO/island-ai/ui/files.txt")
    names=${names//./[.]}
    save_journal || { fail no-journal; return 1; }
    awk -v transports="$XDG_RUNTIME_DIR/trial-transports" -v plain="$([[ ${ISLAND_REHEARSAL:-} == inside ]] && echo 1 || echo 0)" \
        -v kills="$XDG_RUNTIME_DIR/trial-kills" -v absent="$XDG_RUNTIME_DIR/trial-absent" -v files="/($names):[0-9]+" \
        -f "$R/journal.awk" "$T/journal.log" >"$report" || { fail journal-read; return 1; }
    [[ ! -s $report ]] || ship qml-errors.log
    local line
    while read -r line; do
        [[ $line != NOTE* ]] || note "qml-errors ${line:5:240}"
    done <"$report"
    N=$(grep -c '^FAIL ' "$report")
    notifications | jq -e 'type == "array" and all(.[]; .body == "" and
        (.summary == "Gemini đã trả lời xong" or .summary == "Câu trả lời bị ngắt" or .summary == "Tin nhắn chưa được gửi"))' >/dev/null ||
        { fail notification-words; return 1; }
    ((N == 0)) || { fail "journal-$(awk '/^FAIL / {print $2; exit}' "$report")"; return 1; }
}
