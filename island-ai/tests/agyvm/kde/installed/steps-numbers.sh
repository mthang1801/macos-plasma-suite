# shellcheck shell=bash
# Groups D and "slow": numbers against the targets of the design.
# shellcheck disable=SC2034

step_numbers_install() { install_product; }
step_numbers_qml_errors() { check_qml; }
step_slow_install() { install_product; }
step_slow_qml_errors() { check_qml; }

# A cold start: no helper and no CLI. The helper starts when the tab is opened,
# so this is measured from opening it to the first words. No target yet.
step_numbers_first_answer() {
    new_chat || { fail no-new-chat; return 1; }
    close_tab
    stop_helper || { fail did-not-stop; return 1; }
    local began ready
    began=$(now_ms)
    open_ready || { fail not-ready; return 1; }
    ready=$(($(now_ms) - began))
    send q-cold || { fail not-sent; return 1; }
    wait_for 60 begun q-cold || { fail no-answer; return 1; }
    N=$(($(now_ms) - began))
    note "numbers.first-answer: of the $N ms, the tab was ready after $ready ms"
    answered q-cold 30 || { fail no-answer; return 1; }
    # Measure recovery from a killed worker separately.
    close_tab
    end_run || { fail run-did-not-end; return 1; }
    open_ready || { fail not-ready; return 1; }
    began=$(now_ms)
    send q-warm && wait_for 60 begun q-warm 2 || { fail no-answer-without-cli; return 1; }
    note "numbers.first-answer: send to first words after killing the worker: $(($(now_ms) - began)) ms"
    answered q-warm 30 2 || { fail no-answer-without-cli; return 1; }
}

unit_group() {
    local group
    group=$(systemctl --user show -p ControlGroup --value "$UNIT") && [[ $group == /?* ]] && echo "/sys/fs/cgroup$group"
}
unit_pids() {
    local dir
    dir=$(unit_group) && cat "$dir/cgroup.procs" 2>/dev/null
}

# The CLI is let go after 30 idle minutes; here it is killed instead, and the
# group "slow" waits for the real release.
without_cli() {
    helper_runs || { new_chat && send q-mem && answered q-mem 45; } || return 1
    close_tab
    end_run || return 1
    nap 10
}

step_numbers_helper_alone() {
    without_cli || { fail could-not-arrange; return 1; }
    local pid dir current
    pid=$(helper_pid) && [[ $pid =~ ^[1-9][0-9]*$ ]] && helper_alone "$pid" ||
        { fail not-alone; return 1; }
    N=$(awk '/^Pss:/ {print $2}' "/proc/$pid/smaps_rollup") && [[ $N =~ ^[1-9][0-9]*$ ]] ||
        { fail no-reading; return 1; }
    dir=$(unit_group) && read -r current <"$dir/memory.current" && [[ $current =~ ^[1-9][0-9]*$ ]] ||
        { fail no-unit-memory; return 1; }
    note "numbers.helper-alone: the unit's memory.current: $((current / 1024)) KiB"
    ((N <= 40960)) || { fail over-40-MiB; return 1; }
}

# Private_Dirty of plasmashell in KiB, the median of three readings.
shell_kib() {
    local pid=$1 i value
    set -o pipefail
    for i in 1 2 3; do
        value=$(awk '/^Private_Dirty:/ {print $2}' "/proc/$pid/smaps_rollup") || return 1
        [[ $value =~ ^[1-9][0-9]*$ ]] || return 1
        echo "$value"
        ((i == 3)) || nap 0.5
    done | sort -n | sed -n 2p
}

step_numbers_cycles() {
    new_chat && send q-cycles && answered q-cycles 45 || { fail no-answer; return 1; }
    [[ ${CYCLES:-40} == 40 ]] || { fail need-40-openings; return 1; }
    close_tab && plasma restart || { fail no-restart; return 1; }
    shell_back || { fail no-panel; return 1; }
    nap 15
    local pid base i value samples=$T/cycles.log
    pid=$(pgrep -o -x plasmashell)
    [[ $pid =~ ^[1-9][0-9]*$ ]] && base=$(shell_kib "$pid") || { fail no-baseline; return 1; }
    echo "0 $base" >"$samples"
    for ((i = 1; i <= ${CYCLES:-40}; i++)); do
        open_tab || { fail "not-opened-at-$i"; return 1; }
        nap 2
        close_tab || { fail "not-closed-at-$i"; return 1; }
        nap 3
        value=$(shell_kib "$pid") || { fail "no-reading-$i"; return 1; }
        echo "$i $value" >>"$samples"
    done
    ship cycles.log
    [[ $(pgrep -o -x plasmashell) == "$pid" ]] || { fail plasmashell-restarted; return 1; }
    judge_cycles "$samples"
}

judge_cycles() {
    local result reason details
    # Compare the fitted lines before rounding anything for the report.
    result=$(awk '
        function slope(from,    i,x,y,xx,xy,n) {
            for (i=from; i<=40; i++) {
                n++; x+=i; y+=kib[i]; xx+=i*i; xy+=i*kib[i]
            }
            return (n*xy-x*y)/(n*xx-x*x)
        }
        NF != 2 || $1 !~ /^[0-9]+$/ || $1 != NR-1 || $2 !~ /^[1-9][0-9]*$/ {bad=1}
        { kib[NR-1]=$2 }
        END {
            if (bad || NR!=41) exit 1
            long=slope(11); half=slope(20); ten=slope(31)
            worst=long>half ? long : half
            reason="-"
            if (kib[1]-kib[0]>81920) reason="first-over-80-MiB"
            else if (kib[40]-kib[1]>8192) reason="growth-over-8-MiB"
            else if (worst>128) reason="over-128-KiB-per-opening"
            printf "%.3f %s base=%d first=%d last=%d KiB; slope 11..40=%.3f 20..40=%.3f 31..40=%.3f KiB/opening\n",
                worst,reason,kib[0],kib[1],kib[40],long,half,ten
        }' "$1") || { fail invalid-samples; return 1; }
    read -r N reason details <<<"$result"
    note "numbers.cycles: $details"
    [[ $reason == - ]] || { fail "$reason"; return 1; }
}

released_once() {
    local current events
    [[ $1 =~ ^[1-9][0-9]*$ ]] && current=$(helper_pid) && [[ $current == "$1" ]] &&
        events=$(helper_log | grep -cx released) && [[ $events == 1 ]]
}

step_slow_release_30min() {
    new_chat && send q-slow && answered q-slow 45 || { fail no-answer; return 1; }
    local id pid
    pid=$(helper_pid)
    id=$(cli_id q-slow)
    [[ -n $id && $pid =~ ^[1-9][0-9]*$ ]] || { fail no-cli-copy; return 1; }
    delete_chat q-slow || return 1
    close_history
    new_chat && send q-keep && answered q-keep 45 && close_tab || { fail no-kept-conversation; return 1; }
    [[ -n $(cli_pids) && $(cli_names "$id") != 0 ]] || { fail early-release; return 1; }
    local began=$SECONDS
    wait_for 2100 cli_gone || { fail still-running-after-35-min; return 1; }
    N=$((SECONDS - began))
    ((N >= 1740 && N < 1920)) || { fail not-at-30-min; return 1; }
    released_once "$pid" || { fail not-logged; return 1; }
    helper_runs || { fail helper-gone; return 1; }
    wait_for 90 no_cli_names "$id" || { fail deleted-copy-left; return 1; }
    wait_for 20 helper_alone "$pid" || { fail processes-beside-the-helper; return 1; }
    open_ready || { fail no-answer-after; return 1; }
    began=$(now_ms)
    send q-slow2 && wait_for 60 begun q-slow2 2 || { fail no-answer-after; return 1; }
    note "slow.release-30min: first answer after the idle stop: $(($(now_ms) - began)) ms"
    answered q-slow2 60 2 || { fail no-answer-after; return 1; }
}

helper_alone() {
    local current pids
    current=$(helper_pid) && pids=$(unit_pids) && [[ $current == "$1" && $pids == "$1" ]] && run_gone
}

# The broker waits for the old run's egress directory to be removed. Give that
# cleanup enough work to observe the click between unlinking the bus and return.
step_slow_send_at_release() {
    new_chat && send q-edge && answered q-edge 45 || { fail no-answer; return 1; }
    local dir=$XDG_RUNTIME_DIR/island-ai/egress began pid i
    pid=$(helper_pid)
    ui_soon type text=q-edge2 && wait_for 10 state_is '.text == "q-edge2"' || { fail no-draft; return 1; }
    began=$SECONDS
    [[ -S $dir/bus ]] && mkdir "$dir/trial" || { fail no-door; return 1; }
    for ((i=0; i<70000; i++)); do
        : >"$dir/trial/$i" || { fail no-space; return 1; }
    done
    nap 1740
    ui_quiet fast on=1 || { fail no-driver; return 1; }
    while [[ -S $dir/bus ]] && ((SECONDS - began < 1920)); do sleep 0.02; done
    local overlap=0
    [[ ! -S $dir/bus ]] && ui_quiet click name=aiSend && [[ -d $dir/trial ]] && overlap=1
    N=$((SECONDS - began))
    ui_quiet fast on=0
    ((overlap && N >= 1740 && N < 1920)) || { fail missed-release; return 1; }
    released_once "$pid" || { fail no-release; return 1; }
    answered q-edge2 90 2 || { fail lost-or-repeated; return 1; }
}
