#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
export LC_ALL=C
for trace in fixtures/boot{1,2,3}.trace; do
    awk -f verify.awk "$trace"
done
reject() {
    if awk -f verify.awk >/dev/null; then
        echo "Accepted invalid window evidence: $1" >&2
        exit 1
    fi
}
sample=fixtures/boot1.trace
sed 's/3 false/3 true/' "$sample" | reject "replay"
sed '/WINDOW_DEAD/d' "$sample" | reject "no window death"
sed 's/WINDOW_CATALOG true false/WINDOW_CATALOG false false/' "$sample" | reject "no positive control"
sed 's/pid=[0-9]*/pid=42/g' "$sample" | reject "PID reused"
sed 's/pss_kib=[0-9]*/pss_kib=0/g' "$sample" | reject "no PSS"
echo 'PASS window probe and negative controls'
