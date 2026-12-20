#!/usr/bin/env bash
# P0.5K. Only synthetic ACP peers. One diskless guest at a time.
set -euo pipefail
cd -- "$(dirname -- "$0")"
export LC_ALL=C

verify() {
    local mode=$1 trace=$2 ram=4096
    if [[ $mode == recovery-low ]]; then ram=2048; fi
    gawk -v mode="$mode" -v ram="$ram" '
        BEGIN { split("pressure worker-crash service-crash timeout hung", faults); i=1 }
        NR==1 && $0=="ISLAND_ACP mode=--" mode " ram_mib=" ram { next }
        NR==2 && /^ISLAND_ACP kernel=[^ ]+ synthetic-only$/ { next }
        NR==3 && /^ISLAND_ACP available_kib=[0-9]+ headroom_kib=[0-9]+ psi_full=[0-9.]+$/ { next }
        NR<=3 || pass { exit 1 }
        guard && $0!="ISLAND_ACP PASS" { exit 1 }
        /^ISLAND_ACP adopted_exit=(-1|0|43)$/ { next }
        /^ISLAND_ACP drain_us=[0-9]+$/ && !drained { drained=1; next }
        /^ISLAND_ACP hung=cancel-received$/ && i==5 && !stage && !cancel { cancel=1; next }
        /^ISLAND_ACP pair=[a-z-]+ elapsed_us=[0-9]+ cleanup_us=[0-9]+ forced=(true|false)$/ {
            name = stage ? "fresh" : faults[i]
            if (!drained || stage>1 || i>5 || $2!="pair=" name) exit 1
            elapsed=substr($3,12)+0
            cleanup=substr($4,12)+0
            hung=(name=="hung")
            if (elapsed>5000000 || cleanup>elapsed || elapsed<=0) exit 1
            if ($5!=(hung ? "forced=true" : "forced=false")) exit 1
            if (hung && (!cancel || cleanup<3000000)) exit 1
            if ((hung || name=="timeout") && elapsed<500000) exit 1
            drained=0
            stage++
            next
        }
        stage==2 && $0=="ISLAND_ACP fault=" faults[i] " remaining=0 recovered=1" { i++; stage=0; next }
        /^ISLAND_ACP guard=alive fd_delta=0 high=[1-9][0-9]* peak_bytes=[1-9][0-9]* oom=0 remaining=0$/ {
            peak=substr($5,12)+0
            if (i!=6 || guard || drained || peak<16777216 || peak>536870912) exit 1
            guard=1
            next
        }
        guard && $0=="ISLAND_ACP PASS" { pass=1; next }
        { exit 1 }
        END { if (!pass) exit 1 }
    ' <<<"$trace"
}

if [[ $# == 1 && $1 == --replay ]]; then
    for boot in 1 2 3; do
        for mode in recovery-low recovery; do
            verify "$mode" "$(<"fixtures/k-$mode-$boot.trace")"
        done
    done
    for mutation in 's/remaining=0/remaining=1/' 's/oom=0/oom=1/' 's/fd_delta=0/fd_delta=1/' \
        's/high=[0-9]*/high=0/' 's/forced=true/forced=false/' '/hung=cancel-received/d' \
        's/elapsed_us=[0-9]*/elapsed_us=9000000/' '/pair=fresh/d' '/guard=alive/d' '/ISLAND_ACP PASS/d'; do
        if verify recovery "$(sed "$mutation" fixtures/k-recovery-1.trace)"; then
            echo "accepted invalid trace $mutation" >&2
            exit 1
        fi
    done
    echo 'PASS recovery trace checks'
elif (( $# )); then
    exit 2
else
    for mode in recovery-low recovery; do
        trace=$(./run.sh "--$mode") || { printf '%s\n' "$trace" >&2; exit 1; }
        printf '%s\n' "$trace"
        verify "$mode" "$trace"
    done
fi
