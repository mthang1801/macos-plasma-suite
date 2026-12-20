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

# Compare only the allowed stage sequences from both interactive runs.
# Never invoke a login or any model to replay the evidence.
stages() {
    sed -n '/^ISLAND_ACP phase=login$/,$p' "$1"
}
login=fixtures/h1-login.trace
prompt=fixtures/h1-prompt.trace
diff -u <(stages "$login") - <<'TRACE'
ISLAND_ACP phase=login
ISLAND_ACP phase=login-exited private=verified
ISLAND_ACP auth=session-open
ISLAND_ACP prompts=0
ISLAND_ACP lanes=3
ISLAND_ACP logout=discarded fresh=locked
ISLAND_ACP link=prompt verified
ISLAND_ACP PASS
TRACE
diff -u <(stages "$prompt") - <<'TRACE'
ISLAND_ACP phase=login
ISLAND_ACP phase=login-exited private=verified
ISLAND_ACP auth=session-open
ISLAND_ACP phase=select-model
ISLAND_ACP phase=prompt-budget-reserved
ISLAND_ACP model=gemini prompts=1 response=verified
ISLAND_ACP lanes=3
ISLAND_ACP logout=discarded fresh=locked
ISLAND_ACP link=prompt verified
ISLAND_ACP PASS
TRACE
echo 'PASS: login-only and one-turn ACP evidence'
