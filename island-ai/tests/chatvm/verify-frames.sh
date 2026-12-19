#!/usr/bin/env bash
# Replay without a desktop. Pass --gate to also require the performance targets.
set -euo pipefail
cd -- "$(dirname -- "$0")"
export LC_ALL=C
case ${1:-} in
    --gate) gate=1 ;;
    '') gate=0 ;;
    *) exit 2 ;;
esac
n=0
for order in ab ba ba ab; do
    ((++n))
    awk -v order="$order" -v gate="$gate" -f verify.awk "fixtures/frames-$n.trace"
done
reject() {
    local rc=0
    awk -v order=ab -v gate=1 -f verify.awk >/dev/null 2>&1 || rc=$?
    if ((rc != $1)); then
        echo "Unexpected verdict $rc for $2" >&2
        exit 1
    fi
}
sample=fixtures/frames-1.trace
sed '/CHAT_TEXT 32/d' "$sample" | reject 1 "lost preview"
sed 's/CHAT_TEXT 64 /CHAT_TEXT 0 /' "$sample" | reject 1 "replayed preview"
sed 's/CHAT_TEXT 0 [0-9]*/CHAT_TEXT 0 0/' "$sample" | reject 1 "zero time"
sed 's/CHAT_ORDER ab/CHAT_ORDER ba/' "$sample" | reject 1 "wrong order"
sed 's/CHAT_DRAIN [0-9]*/CHAT_DRAIN 8001/' "$sample" | reject 1 "late completion"
sed 's/CHAT_RESULT 192 128/CHAT_RESULT 192 127/' "$sample" | reject 1 "lost reply"
sed 's/CHAT_TEXT 0 [0-9]*/CHAT_TEXT 0 250001/' "$sample" | reject 2 "late display"
sed -E 's/(CHAT_SWAPS software [0-9]+) [0-9]+/\1 61441/' "$sample" | reject 2 "memory"
sed -E '/^CHAT_SWAPS /s/ [0-9]+$/ 250001/' "$sample" | reject 2 "stall"
# Keep the same number and total duration of intervals but force alternate
# slow and fast frames in the candidate only.
awk '
    /^CHAT_RUN / {candidate=($3=="framed")}
    candidate && /^CHAT_US / {
        for (i=3;i<NF;i+=2) { $i+=$(i+1)-1; $(i+1)=1 }
    }
    {print}
' "$sample" | reject 2 "p95 regression"
echo "PASS frame comparison evidence and negative controls"
