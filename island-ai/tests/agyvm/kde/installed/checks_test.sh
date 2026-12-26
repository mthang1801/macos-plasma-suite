#!/usr/bin/env bash
# Exercise the real verdicts with invented observations. No desktop commands.
# shellcheck disable=SC2034,SC2317,SC2329
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-check.XXXXXXXX") || exit 1
trap 'rm -r -- "$work"' EXIT
HOME=$work R=$here CONSOLE=$work/lines ART=/dev/null TRIAL=/bin/false XDG_RUNTIME_DIR=$work
for part in lib steps-life steps-numbers steps-desktop steps-setup; do
    # shellcheck source=/dev/null
    . "$here/$part.sh"
done
mkdir -p "$T" "$REPO/island-ai/ui" "$T"/{before,after}
echo TrialChat.qml >"$REPO/island-ai/ui/files.txt"
failed=0
bad() { echo "FAIL $*"; failed=1; }
reject() {
    local name=$1
    shift
    if ( echo 0 >"$work/sent"; "$@" ); then bad "$name passed"; fi
}
accept() {
    local name=$1
    shift
    ( "$@" ) || bad "$name failed"
}
nap() { :; }
wait_for() { shift; "$@"; }
tidy() { :; }
evidence() { :; }
journalctl() { printf '%s\n' "$journal"; }
systemctl() { [[ $* == *kill* ]] && echo "$*" >"$work/kill"; return 0; }
sudo() { echo "$*" >"$work/rtc"; }
new_chat() { :; }
open_tab() { :; }
open_ready() { :; }
close_tab() { :; }
close_history() { :; }
helper_stopped() { :; }
stop_helper() { :; }
shell_up() { :; }
shell_back() { :; }
ui_soon() { :; }
send() { [[ ${fault:-} != send || $1 != q-full* ]]; }
state_is() { jq -e "$1" <<<"$state" >/dev/null; }
state_of() { jq -r "$1" <<<"$state"; }
ui() {
    case $1 in
        state) echo "$state" ;;
        count) echo "$counts" ;;
        answer) echo "$answer" ;;
        models) echo "${models}" ;;
        dnd-state) echo "$dnd" ;;
    esac
}
state='{"phase":"ready","tab":true,"expanded":true,"activeTab":"ai","fits":true}'
counts='{"count":2,"live":0}'
answer='{"heads":2,"ends":2,"turn":1,"ordered":true,"live":0}'
mkdir -p "$STATE/cli/.gemini/island/conversations"
db=$STATE/cli/.gemini/island/conversations/one.db
printf 'q one\nq one\n' >"$db"
reject duplicate-receipt received_once q 1
echo 'q one' >"$db"
accept one-receipt received_once q 1
received_once() { :; }
reject duplicate-head begun q
reject duplicate-answer answer_in q
counts='{"count":1,"live":0}'
answer='{"heads":1,"ends":1,"turn":2,"ordered":true,"live":0}'
reject wrong-turn answer_in q 1
accept right-turn answer_in q 2
answer='{"heads":1,"ends":1,"turn":1,"ordered":false,"live":0}'
reject reversed answer_in q 1
answer='{"heads":1,"ends":1,"turn":1,"ordered":true,"live":0}'
accept complete answer_in q 1

words='[]'
notifications() { echo "$words"; }
for journal in 'plasmashell[71]: file:///com.macosglass.island/contents/ui/main.qml:3' \
    'plasmashell[71]: error when loading applet' \
    'Process 71 (plasmashell) dumped core.' 'Process 33 (island-ai) dumped core.' \
    'plasma-plasmashell.service: code=dumped' 'macos-island-ai.service: code=killed' \
    'plasma-plasmashell.service: Failed with result' 'macos-island-ai.service: Failed with result'; do
    reject "$journal" check_qml
done
journal=$'plasmashell[71]: up\nStopping plasma-plasmashell.service\nplasmashell[71]: error when loading applet\nProcess 71 (plasmashell) dumped core.\nplasma-plasmashell.service: Main process exited, code=dumped\nplasma-plasmashell.service: Failed with result'
reject unverified-stop check_qml
journal=$'plasmashell[71]: up\nStopping plasma-plasmashell.service\nplasmashell[71]: error when loading applet'
accept stopping check_qml
grep -q 'ISLAND_NOTE .*71' "$CONSOLE" || bad no-stop-note
journal+=$'\nplasmashell[72]: error when loading applet'
reject other-pid check_qml
journal+=$'\nStarted plasma-plasmashell.service\nplasma-plasmashell.service: code=killed'
reject later-crash check_qml
journal=$'Stopping macos-island-ai.service\nmacos-island-ai.service: code=killed'
reject unexpected-helper-death check_qml
echo 123 >"$work/trial-kills"
journal=$'macos-island-ai.service: Sent signal SIGKILL to main process 123 (island-ai) on client request.\nmacos-island-ai.service: Main process exited, code=killed, status=9/KILL\nmacos-island-ai.service: Failed with result \'signal\'.'
accept planned-kill check_qml
journal=${journal/ on client request/} reject unrequested check_qml
journal+=$'\nmacos-island-ai.service: Main process exited, code=killed, status=9/KILL'
reject second-kill check_qml
journal='Dec 25 23:55:55.533989 localhost-live plasmashell[1676]: error when loading applet "com.macosglass.island" QList("Error loading Applet: package com.macosglass.island does not exist.", "Could not find requested component: com.macosglass.island")'
reject absent-unannounced check_qml
echo 1676 >"$work/trial-absent"
accept absent-package check_qml
grep -q '^ISLAND_NOTE qml-errors package absent after the power cut count=1$' "$CONSOLE" || bad no-absent-note
rm -- "$work/trial-absent"
journal='Starting macos-island-ai.service - Island AI'
reject restarted step_life_close_no_start
journal='Starting macos-island-ai.service - Island AI'
stop_during_close() {
    helper_pid() { echo 0; }
    journalctl() { echo "Starting macos-island-ai.service - Island AI"; }
    step_life_close_no_start
}
reject transient-start stop_during_close
journal="Started macos-island-ai.service - Island AI"
reject started-only step_life_close_no_start
no_log() {
    journalctl() { return 1; }
    step_life_close_no_start
}
reject unavailable-start-log no_log
run_group life 1 install
grep -q '^ISLAND_STEP life.qml-errors ' "$CONSOLE" || bad single-step

answered() { :; }
begun() { :; }
slept() { :; }
state_is() { :; }
reject short-sleep step_life_suspend
short_nap() {
    date() { cat "$work/clock"; }
    echo 100 >"$work/clock"
    sudo() { echo 260 >"$work/clock"; }
    answered() { echo 300 >"$work/clock"; }
    step_life_suspend
}
reject short-nap short_nap
short_wall() {
    date() { cat "$work/clock"; }
    echo 100 >"$work/clock"
    sudo() { echo 310 >"$work/clock"; }
    answered() { echo 280 >"$work/clock"; }
    step_life_suspend
}
reject short-wall short_wall
grep -Eq -- '-s (2[0-9][0-9]|[3-9][0-9][0-9])$' "$work/rtc" || bad rtc-duration
pgrep() { echo 123; }
shell_kib() {
    case $fault in
        missing) return 1 ;;
        partial) echo 400000; [[ ${i:-0} != 16 ]] ;;
        zero) echo 0 ;;
        leak) echo $((400000 + (${i:-0} < 20 ? ${i:-0} : 20) * 4096)) ;;
        *) echo 400000 ;;
    esac
}
for fault in partial missing zero leak; do reject "$fault" step_numbers_cycles; done
fault=ok
CYCLES=10 reject short-run step_numbers_cycles
accept full-run step_numbers_cycles
awk 'BEGIN {for (i=0; i<=40; i++) print i, 400000+(i>=5 ? 8193 : 0)}' >"$work/flat"
reject early-jump judge_cycles "$work/flat"
fill_disk() { :; }
df() { echo Avail; [[ $fault == space ]] && echo 12 || echo 0; }
picture() { mkdir -p "${1%/*}"; [[ $fault != pictures || $1 == *answer.png ]] && echo x >"$1"; }
rows_match() { :; }
counted() { case $fault in warning) echo 0 ;; twice) echo 2 ;; *) echo 1 ;; esac; }
for fault in warning twice send space; do reject "disk $fault" step_life_disk_full; done
fault=ok
accept disk step_life_disk_full
late_full() {
    local replied=no
    answered() { if [[ $1 == q-full ]]; then replied=yes; fi; }
    df() { echo Avail; [[ $replied == yes ]] && echo 0 || echo 4096; }
    step_life_disk_full
}
reject late-full late_full
slow_fill() {
    local seconds=0
    send() { if [[ $1 =~ ^q-full.*slow=([0-9]+) ]]; then seconds=${BASH_REMATCH[1]}; fi; }
    fill_disk() { ((seconds > 30)); }
    step_life_disk_full
}
accept slow-fill slow_fill
missed_worker() {
    pgrep() { return 1; }
    kill() { return 1; }
    pkill() { return 1; }
    run_gone() { :; }
    end_run
}
reject worker-already-dead missed_worker
kill_worker_only() {
    pgrep() {
        printf '%s\n' '/usr/bin/bwrap --args 6 -- /island-ai worker run' '/island-ai worker run gemini-4-hydrogen medium' |
            awk -v pattern="${!#}" '$0 ~ pattern {print 5909 + NR}'
    }
    helper_pid() { echo 4321; }
    kill() { [[ $* == 5911 ]]; }
    run_gone() { :; }
    end_run
}
accept worker-only kill_worker_only
grep -q '^4321 .* end_run$' "$work/trial-transports" || bad no-worker-record
helper_pid() { echo 789; }
kill_helper
grep -q -- '--kill-whom=main' "$work/kill" || bad killed-whole-group
send() { [[ ${new:-0} == 1 ]]; }
ui_soon() { new=1; }
STEP_GROUP=life.kill-turn
reject fallback again q
cli_pids() { :; }
send() { :; }
rows_match() { return 1; }
reject lost-question step_life_kill_turn
only_after_reselect() {
    rows_match() { :; }
    ui_soon() { if [[ $1 == row ]]; then resumed=yes; fi; return 0; }
    send() { [[ $1 != q-kill2 || ${resumed:-} == yes ]]; }
    step_life_kill_turn
}
reject needs-reselect only_after_reselect
replace_agy() { :; }
count_is() { [[ $1 != *q-v1b* ]]; }
cli_pids() { echo 33; }
reject new-version-in-old-run step_life_agy_replaced
send() { :; }
ensure_off() { :; }
snapshot() { :; }
touch "$T"/{before,after}/{files,sums}
reject no-snapshots step_setup_after_remove
models='{"open":true}'
fault=pictures
reject missing-pictures look fusion
fault=ok
kwriteconfig6() { :; }
restart_shell() { :; }
pgrep() { echo "$$"; }
reject no-fusion step_desktop_fusion
unrelated_fusion() {
    tr() { echo OTHER=Fusion; }
    step_desktop_fusion
}
reject unrelated-fusion unrelated_fusion
state='{"fits":false,"phase":"ready"}'
state_is() { jq -e "$1" <<<"$state" >/dev/null; }
reject clipped look scale-2
state='{"phase":"ready","fits":true,"history":false}'
models='{"open":false}'
reject missing-model-view look fusion
ui_models_only() {
    ui() { [[ $1 == models ]] && echo '{"open":true}'; }
    look fusion
}
reject missing-history-view ui_models_only
state='{"phase":"ready","fits":true,"history":true}'
reject missing-model-only look fusion
accept three-views ui_models_only
state='{"phase":"ready","tab":true,"expanded":true,"activeTab":"ai","fits":true}'
notified() { cat "$work/sent"; }
more_notified_than() { echo 1 >"$work/sent"; }
notifications() { echo "$words"; }
observe_popups() { :; }
stop_observing() { :; }
no_popup() { jq -e '.popup == false' <<<"$dnd" >/dev/null; }
words='[{"summary":"Gemini đã trả lời xong","body":"q-dnd"}]'
dnd='{"on":true,"inhibited":true,"popup":false}'
reject notification-leak closed_answer q-private
words='[{"summary":"q-private","body":""}]'
reject wrong-summary closed_answer q-private
words='[{"summary":"Gemini đã trả lời xong","body":""}]'
echo 0 >"$work/sent"
accept fixed-text closed_answer q-private
words='[{"summary":"Câu trả lời bị ngắt","body":"private"}]'
journal="shell up"
reject leaked-interruption check_qml
words='[{"summary":"Tin nhắn chưa được gửi","body":""}]'
accept unsent-notification check_qml
words='[{"summary":"Tin nhắn chưa được gửi","body":"private"}]'
reject leaked-unsent check_qml
words='[{"summary":"Gemini đã trả lời xong","body":""}]'
dnd='{"on":false,"popup":false}'
reject dnd-off step_desktop_do_not_disturb
dnd='{"on":true,"inhibited":true,"popup":true}'
reject popup step_desktop_do_not_disturb
dnd='{"on":true,"inhibited":true,"popup":false}'
control() {
    local dnd=$dnd mode=$1
    ui() {
        case $1 in
            dnd) dnd='{"on":false,"inhibited":false,"popup":false}' ;;
            dnd-state) echo "$dnd" ;;
        esac
    }
    more_notified_than() { echo $(($1 + 1)) >"$work/sent"; }
    notifications() { jq --argjson n "$(notified)" '.[0] as $x | [range($n) | $x]' <<<"$words"; }
    popup_seen() { [[ $mode == visible && $(notified) == 2 ]]; }
    echo 0 >"$work/sent"
    step_desktop_do_not_disturb
}
reject silent-observer control silent
accept quiet control visible
((failed)) || echo "checks: ok"
exit "$failed"
