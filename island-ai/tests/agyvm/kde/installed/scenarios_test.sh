#!/usr/bin/env bash
# The new cases must reach their last check before they can pass.
# shellcheck disable=SC2034,SC2317,SC2329
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-scenarios.XXXXXXXX") || exit 1
trap 'rm -r -- "$work"' EXIT
HOME=$work R=$here CONSOLE=$work/lines ART=/dev/null TRIAL=/bin/false XDG_RUNTIME_DIR=$work
for part in lib steps-life steps-setup steps-numbers; do
    # shellcheck source=/dev/null
    . "$here/$part.sh"
done
mkdir -p "$STATE/cli/.gemini/island" "$T"
failed=0
expect() {
    local code=0
    WHY=-
    if ! declare -F "$1" >/dev/null; then echo "missing $1"; failed=1; return; fi
    "$1" >"$work/out" || code=1
    if [[ $WHY != "$2" || $code != "$([[ $2 == - ]] && echo 0 || echo 1)" ]]; then
        echo "FAIL $1 returned $code why=$WHY, expected $2"
        failed=1
    fi
}
wait_for() { shift; "$@"; }
nap() { :; }
new_chat() { :; }
send() { :; }
answered() { [[ $1 != "$lost" ]]; }
begun() { :; }
close_tab() { :; }
open_tab() { :; }
open_ready() { :; }
state_is() { jq -e "$1" <<<"$state" >/dev/null; }
state_of() { jq -r "$1" <<<"$state"; }
count_is() { :; }
ui_soon() { :; }
ui() { :; }
helper_processes() { :; }
cli_pids() { :; }
helper_pid() { echo 123; }
systemctl() { printf '%s\n' "$limits"; }
unit_pids() { echo "$stub_pids"; }
journalctl() { echo "$entries"; }
run_gone() { :; }
helper_log() { echo "$entries"; }
cli_id() { echo abc; }
lost=-
limits=$'MemoryHigh=671088640\nMemoryMax=1073741824\nTasksMax=256\nCPUQuotaPerSecUSec=500ms\nOOMPolicy=continue\nKillMode=mixed\nNoNewPrivileges=yes\nUMask=0077'
settings=$STATE/cli/.gemini/island/settings.json
echo '{"useG1Credits":true}' >"$settings"
expect step_life_limits credits
echo '{"useG1Credits":false}' >"$settings"
expect step_life_limits -
limits=${limits/TasksMax=256/TasksMax=infinity}
expect step_life_limits unit-limits
state='{"phase":"ready"}'
expect step_life_reopen not-streaming
state='{"phase":"streaming"}'
expect step_life_stop not-stopped
state='{"phase":"disconnected","words":"Cuộc trò chuyện vẫn còn trên máy. Kết nối lại để đọc và hỏi trong cuộc mới."}'
expect step_life_disconnect cli-data-left
disconnected=$state
state='{"phase":"ready","model":"gemini-4-hydrogen"}'
expect step_life_model model-unchanged
model_restart() {
    local state=$state current=123
    ui_soon() {
        if [[ $1 == model ]]; then state='{"phase":"ready","model":"gemini-4-helium"}'; fi
    }
    helper_pid() { echo "$current"; }
    stop_helper() {
        if [[ $restart != same ]]; then current=456; fi
        if [[ $restart == reset ]]; then state='{"phase":"ready","model":"gemini-4-hydrogen"}'; fi
    }
    count_is() { [[ $current == 123 || $restart != wrong-cli ]]; }
    step_life_model
}
(
    failed=0
    restart=reset
    expect model_restart model-not-restored
    restart=same
    expect model_restart no-helper-restart
    restart=wrong-cli
    expect model_restart model-not-restored
    restart=ok
    expect model_restart -
    exit "$failed"
) || failed=1
expect step_life_attachments not-staged
expect step_life_emergency still-running
entries='Started macos-island-ai.service - Island AI'
expect step_setup_new_login process-before-login-use
before_login() (
    entries='user session started'
    run_gone() { return 1; }
    check_qml() { :; }
    step_setup_new_login
)
if before_login; then echo "FAIL orphan before login"; failed=1; fi
orphan() (
    state='{"expanded":true,"tab":true,"gone":true}'
    systemctl() { echo masked; }
    helper_pid() { echo 0; }
    helper_processes() { echo 123; }
    step_life_emergency
)
if orphan >/dev/null; then echo "FAIL orphan after mask"; failed=1; fi
entries=released
check_memory() (
    without_cli() { :; }
    unit_group() { echo "$work"; }
    echo 10240 >"$work/memory.current"
    unit_pids() { echo "$$"; echo 999999999; }
    step_numbers_helper_alone 2>/dev/null
)
if check_memory; then echo 'FAIL incomplete unit memory'; failed=1; fi
# A read error may still have emitted a valid-looking PID.
broken_read() (
    unit_pids() { echo 123; return 1; }
    helper_alone 123
)
if broken_read; then echo "FAIL cgroup read"; failed=1; fi
rehearsal() (
    ensure_on() { return 1; }
    check_qml() { return 0; }
    step_setup_qml_errors
)
if ! rehearsal; then echo 'FAIL rehearsal requires setup'; failed=1; fi
if ! declare -F released_once >/dev/null || ! released_once 123 || released_once "" || released_once 456; then
    echo 'FAIL release identity'
    failed=1
fi
test_release() {
    local elapsed=1711 stub_pids=123 entries=released
    cli_pids() { echo 456; }
    cli_gone() { SECONDS=$((SECONDS + elapsed)); }
    cli_names() { echo 3; }
    no_cli_names() { :; }
    close_history() { :; }
    delete_chat() { :; }
    expect step_slow_release_30min not-at-30-min
    elapsed=1800
    expect step_slow_release_30min -
    entries=$'released\nreleased'
    expect step_slow_release_30min not-logged
    entries=released lost=q-slow2
    expect step_slow_release_30min no-answer-after
    lost=-
}
test_release
test_deaths() {
    local next=0
    stop_helper() { :; }
    cli_pids() { echo 123; }
    kill() { next=$((next + 1)); }
    close_tab() { next=4; }
    open_tab() { [[ $next == 4 ]] && state='{"phase":"stopped","strip":"Gemini đã dừng nhiều lần liên tiếp."}'; return 0; }
    expect step_life_three_deaths -
}
test_deaths
[[ $(grep -c " three-deaths$" "$work/trial-transports") == 3 ]] || { echo "FAIL missing death records"; failed=1; }
stub_pids=$'123\n456'
if ! declare -F helper_alone >/dev/null || helper_alone 123; then echo "FAIL leftover"; failed=1; fi
old_chat() {
    local state=$disconnected STATE=$work/no-cli
    ui_soon() {
        if [[ $1 == row ]]; then state='{"phase":"ready","readOnly":true,"history":false}'; fi
    }
    ui() {
        case $1 in
            answer) printf '{"heads":1,"ends":1,"turn":%d,"ordered":true,"live":0}\n' "$old_turn" ;;
            state) echo "$state" ;;
        esac
    }
    step_life_disconnect
}
entries=-
old_turn=2
expect old_chat old-chat
old_turn=1
expect old_chat -
grep -q ' disconnect$' "$work/trial-transports" || { echo "FAIL missing disconnect record"; failed=1; }
((failed)) || echo 'scenarios: ok'
exit "$failed"
