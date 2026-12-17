#!/usr/bin/env bash
# Exercise the launcher without booting an operating system.
set -euo pipefail
cd -- "$(dirname -- "$0")/.."
work=$(mktemp -d /tmp/island-vm-smoke.XXXXXXXX)
trap 'rm -r -- "$work"' EXIT
truncate -s 8M "$work/empty.raw"
before=$(sha256sum "$work/empty.raw")
for pair in low:2048 reduced:3072 standard:4096 normal:8192; do
    mode=${pair%:*}
    mib=${pair#*:}
    timeout 15 ./test-vm.sh "$mode" "$work/empty.raw" --probe > "$work/result" <<'QMP'
{"execute":"qmp_capabilities"}
{"execute":"query-kvm","id":"kvm"}
{"execute":"query-memory-size-summary","id":"ram"}
{"execute":"query-cpus-fast","id":"cpus"}
{"execute":"human-monitor-command","arguments":{"command-line":"info network"},"id":"net"}
{"execute":"query-block","id":"disk"}
{"execute":"quit"}
QMP
    jq -se --argjson mib "$mib" '
        map(select(.id)) | map({key:.id,value:.return}) | from_entries |
        .kvm.enabled and .ram["base-memory"] == ($mib * 1048576) and
        (.cpus|length)==2 and .net=="" and (.disk|length)==1 and
        .disk[0].inserted.image.format=="qcow2" and
        .disk[0].inserted.image["backing-image"].format=="raw"
    ' "$work/result" >/dev/null
    [[ $(sha256sum "$work/empty.raw") == "$before" ]]
    echo "PASS $mode, ${mib} MiB, two vCPUs, disposable disk, no NIC"
done
