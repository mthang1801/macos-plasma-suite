#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

rc=0
offenders="$(grep -rnE --include='*.qml' '#[A-Za-z_][A-Za-z0-9_]*=(["'\''][[:space:]]*\+|\$\{)' "$REPO_ROOT/plasmoids" 2>/dev/null)" || rc=$?
if [[ $rc -eq 0 ]]; then
    echo "FAIL: command name suffixes built from counters found:" >&2
    echo "$offenders" >&2
    exit 1
fi
if [[ $rc -ne 1 ]]; then
    echo "Error: grep failed with status $rc" >&2
    exit "$rc"
fi

rc=0
deletes="$(grep -rnE --include='*.qml' 'delete[[:space:]]+([A-Za-z_][A-Za-z0-9_]*\.)*pending[A-Za-z0-9_]*\[' "$REPO_ROOT/plasmoids" 2>/dev/null)" || rc=$?
if [[ $rc -eq 0 ]]; then
    echo "FAIL: plain-object delete on pending* map found:" >&2
    echo "$deletes" >&2
    exit 1
fi
if [[ $rc -ne 1 ]]; then
    echo "Error: grep failed with status $rc" >&2
    exit "$rc"
fi

rc=0
acquire_files="$(grep -rl --include='*.qml' 'CommandSlots\.acquire' "$REPO_ROOT/plasmoids" 2>/dev/null)" || rc=$?
if [[ $rc -ne 0 ]]; then
    echo "Error: no CommandSlots.acquire caller found (grep status $rc)" >&2
    exit 1
fi

# Each engine that connects an acquired name needs its own release in onSourceRemoved.
failed=0
while IFS= read -r file; do
    engines="$(awk '/CommandSlots\.acquire\(/ { want = 1 }
        want && match($0, /[A-Za-z0-9_]+\.connectSource\(/) {
            split(substr($0, RSTART, RLENGTH), part, "."); print part[1]; want = 0
        }' "$file" | sort -u | grep -c . || true)"
    releases="$(grep -A2 'onSourceRemoved' "$file" | grep -c 'CommandSlots\.release(' || true)"
    if (( engines == 0 || releases < engines )); then
        echo "FAIL: $file: $engines engine(s) use acquired names, $releases release(s) in onSourceRemoved" >&2
        failed=1
    fi
done <<< "$acquire_files"
if (( failed )); then
    exit 1
fi

echo "OK: command slot and pending-map checks passed"
