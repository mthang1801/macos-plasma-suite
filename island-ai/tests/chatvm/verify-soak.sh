#!/usr/bin/env bash
# The single-quoted snippets below use awk fields, not shell parameters.
# shellcheck disable=SC2016
# Replay the recorded trial and reject missing/malformed evidence offline.
set -euo pipefail
cd -- "$(dirname -- "$0")"
export LC_ALL=C
trace=fixtures/soak.trace
replay() { gawk -v order=soak -v gate=1 -f soak.awk "$@"; }
replay "$trace"
reject() {
    local rc=0
    gawk "$2" "$trace" | replay >/dev/null 2>&1 || rc=$?
    if ((rc != $1)); then
        echo "expected $1, got $rc for $2" >&2
        exit 1
    fi
}
# Invalid or incomplete evidence must fail independently of performance.
reject 1 '$1=="CHAT_OPEN" && !seen++ {next} {print}'
reject 1 '$1=="CHAT_SCROLL" && !seen++ {next} {print}'
reject 1 '!/^CHAT_STAGE idle/'
reject 1 '!/^CHAT_BLOCK 20 /'
reject 1 '!/^CHAT_END/'
reject 1 '/^CHAT_BLOCK 40 / {$5--} {print}'
reject 1 '/^CHAT_BLOCK 30 / {$6--} {print}'
reject 1 '/^CHAT_STAGE idle/ {idle=1} idle && /^CHAT_STAT/ {$5=1} {print}'
reject 1 '/^CHAT_PEAK/ {$2=1024} {print}'
reject 1 '/^CHAT_STAT/ && $2>2000 && $2<2010 {next} {print}'
# Structurally valid traces above budget have a distinct exit code.
reject 2 '/^CHAT_BLOCK 35 / {$9=65000} {print}'
reject 2 '/^CHAT_BLOCK 35 / {$8=251} {print}'
reject 2 '/^CHAT_SCROLL 10 / {$5=21000; $6=22000; $7=30000} {print}'
reject 2 '/^CHAT_STAT/ && $2>2000 {$3+=20000000} {print}'
echo 'PASS soak replay and negative controls'
