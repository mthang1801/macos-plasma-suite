#!/usr/bin/env bash
# When the host leaves off watching a guest. A "sleep" stands for the VM.
set -euo pipefail # as run.sh has it
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=watch.sh
. "$here/watch.sh"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-watch.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
stop_vm() { kill "$vm" 2>/dev/null || :; wait "$vm" 2>/dev/null || :; }

failed=0
bad() { echo "watch_test: $*"; failed=1; }
watched() { # guest's life in seconds, limit, lines of the guest...
    local life=$1 limit=$2 from=$SECONDS
    shift 2
    printf '%s\r\n' "$@" >"$work/status"
    : >"$work/lines"
    cut=0
    sleep "$life" &
    vm=$!
    END_GRACE=${GRACE:-3} watch_guest "$work/status" "$work/lines" "$limit" >/dev/null
    took=$((SECONDS - from))
    stop_vm
}

# The guest says it has ended and does not power off (seen after a suspend).
watched 60 30 "ISLAND_STEP a.b PASS n=- why=-" ISLAND_END
((took <= 8)) || bad "a guest that does not power off is waited for: ${took} s"
grep -q '^ISLAND_NOTE host: no power off 3 s after the end' "$work/lines" || bad "the note: $(tail -n 1 "$work/lines")"
# It powers off in time: nothing is said of it.
watched 2 30 ISLAND_END
! grep -q '^ISLAND_NOTE host' "$work/lines" || bad "a note for a guest that powered off"
# No end at all: the limit.
watched 60 3 ISLAND_NOTE
grep -q '^ISLAND_NOTE host: no end after 3 s' "$work/lines" || bad "the limit is not kept"
# The end comes shortly before the limit: the guest still gets its time.
GRACE=6 watched 4 2 ISLAND_END
! grep -q '^ISLAND_NOTE host' "$work/lines" || bad "an end near the limit: $(tail -n 1 "$work/lines")"
# The power cut.
watched 60 30 ISLAND_POWEROFF
((cut == 1 && took <= 5)) || bad "the power is not cut at once"

((failed)) || echo "watch_test: ok"
exit "$failed"
