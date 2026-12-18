#!/usr/bin/env bash
# Recompute the P0.5D ledger, then exercise failure paths without KVM.
set -euo pipefail
cd -- "$(dirname -- "$0")"
export LC_ALL=C
for mode in load-low load cold-low cold; do
    for boot in 1 2 3; do
        gawk -v profile="$mode" -f summary.awk "fixtures/$mode-$boot.trace"
    done
done
reject() {
    if gawk -v profile="${2-load}" -f summary.awk >/dev/null 2>&1; then
        echo "accepted invalid trace: $1" >&2
        exit 1
    fi
}
sample=fixtures/load-1.trace
reject "mixed profiles" <fixtures/load-low-1.trace
sed '5,6d' "$sample" | reject "sample gap"
sed '5s/cpu_us=[0-9]*/cpu_us=0/' "$sample" | reject "CPU reset"
sed 's/chunks=96000/chunks=95999/' "$sample" | reject "missing chunk"
sed 's/pids.current=0/pids.current=1/' "$sample" | reject "surviving process"
sed 's/memory.events.oom=0/memory.events.oom=1/' "$sample" | reject "OOM"
sed -E '/group=ai /s/cpu.stat.usage_usec=[0-9]+/cpu.stat.usage_usec=24000000/' "$sample" | reject "CPU budget"
sed -E '/group=ai /s/memory.peak=[0-9]+/memory.peak=555555555/' "$sample" | reject "RAM budget"
sed 's/sha256=4/sha256=b/' fixtures/cold-1.trace | reject "CLI mismatch" cold
sed '$d' "$sample" | reject "incomplete run"
echo 'PASS load trace checks'
