#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
export LC_ALL=C
for trace in fixtures/boot{1,2,3}.trace; do
    awk -f verify.awk "$trace"
done
reject() {
    if awk -f verify.awk >/dev/null 2>&1; then
        echo "Accepted invalid chat evidence for $1" >&2
        exit 1
    fi
}
sample=fixtures/boot1.trace
sed '0,/CHAT_US 0 /{ /CHAT_US 0 /d; }' "$sample" | reject "missing intervals"
sed 's/CHAT_RESULT 192 128/CHAT_RESULT 192 127/' "$sample" | reject "lost batch"
sed -E 's/^(CHAT_US [0-9]+) .*/\1 1/' "$sample" | reject "truncated batches"
sed -E '/^CHAT_US /s/ [1-9][0-9]*$/ 999999/' "$sample" | reject "wrong duration"
sed -E '/^CHAT_RUN software static$/p' "$sample" | reject "duplicate trial"
sed 's/640 720/500 500/' "$sample" | reject "wrong window size"

sed 's/CHAT_SWAPS software/CHAT_SWAPS opengl/' "$sample" | reject "renderer fallback"
sed 's/60 52/60 0/' "$sample" | reject "missing preedit"
sed 's/02137c/000000/' "$sample" | reject "incorrect Markdown"
sed '/CHAT_END/d' "$sample" | reject "unfinished boot"
echo 'PASS chat evidence and negative controls'
