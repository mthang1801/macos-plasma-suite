#!/usr/bin/env bash
# Replay r9/numbers5 with the same shuffle on every awk implementation.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
. ./steps-numbers.sh
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-cycles.XXXXXXXX") || exit 1
trap 'rm -r -- "$work"' EXIT
note() { echo "$*" >"$work/note"; }
fail() { return 1; }
awk -v dir="$work" '
    { y[$1]=$2 }
    END {
        seed=42
        for (run=1; run<=200; run++) {
            for (i=0; i<=40; i++) a[i]=y[i]
            for (i=40; i>1; i--) {
                seed=seed*16807%2147483647
                j=1+seed%i
                tmp=a[i]; a[i]=a[j]; a[j]=tmp
            }
            file=dir "/" run
            for (i=0; i<=40; i++) print i,a[i] >file
            close(file)
        }
    }' "${1:-numbers5.txt}" || exit 1
rejected=0 missed=0
for i in {1..200}; do
    judge_cycles "$work/$i" || ((rejected+=1))
    awk '{print $1, $2 + 190*$1}' "$work/$i" >"$work/growing" || exit 1
    if judge_cycles "$work/growing"; then ((missed+=1)); fi
done
echo "cycles: $rejected/200 shuffles rejected, $missed/200 leaks missed"
failed=0
((rejected == 0 && missed == 0)) || failed=1
grep -q '31..40=' "$work/note" || { echo 'FAIL last ten missing'; failed=1; }
growth() {
    awk -v first="$1" -v rate="$2" 'BEGIN {print 0,400000; for(i=1;i<=40;i++) print i,400000+first+int((i-1)*rate)}' >"$work/test"
    judge_cycles "$work/test"
}
growth 81920 128 || { echo 'FAIL boundary'; failed=1; }
for rate in 128.25 190; do
    if growth 50000 "$rate"; then echo "FAIL slope $rate"; failed=1; fi
done
if growth 81921 0; then echo 'FAIL opening over 80 MiB'; failed=1; fi
exit "$failed"
