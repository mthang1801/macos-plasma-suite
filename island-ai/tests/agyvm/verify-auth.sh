#!/usr/bin/env bash
# No CLI or upstream. Prove that a rejected CONNECT keeps the guest failure
# visible and cannot be mistaken for a successful transport probe.
set -euo pipefail
cd -- "$(dirname -- "$0")"
if trace=$(./run.sh --auth-fault); then
    echo 'Fault unexpectedly passed' >&2
    exit 1
fi
grep -qx 'ISLAND_ACP bridge_failure=policy' <<<"$trace"
grep -qx 'ISLAND_ACP bridge=blocked' <<<"$trace"
grep -qx 'ISLAND_ACP BLOCKED exit status 32' <<<"$trace"
grep -qx 'ISLAND_ACP terminal=private echo=off' <<<"$trace"
if grep -qE 'PASS|verified|https?://|@' <<<"$trace"; then exit 1; fi
echo 'PASS: synthetic denial retained only bounded status'
