#!/usr/bin/env bash
# fill_disk and setup() on a disk that is full. A tmpfs in a mount namespace
# stands for the guest's ext4; its fallocate refuses the last megabytes, as
# ext4 does, which needs blocks of its own for what it allocates.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)

if [[ ${1:-} != inside ]]; then
    work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-fill.XXXXXXXX")
    trap 'rm -r -- "$work"' EXIT
    mkdir "$work/disk" "$work/run"
    unshare -Urm bash "$here/fill_test.sh" inside "$work"
    exit
fi
work=$2
mount -t tmpfs -o size=64m none "$work/disk" || exit 1
export HOME=$work/disk XDG_RUNTIME_DIR=$work/run
# shellcheck source=lib.sh
. "$here/lib.sh"
# shellcheck source=steps-life.sh
. "$here/steps-life.sh"

kept=$((2 * 1024 * 1024))
fallocate() { # -l BYTES FILE
    local free
    free=$(df --output=avail -B1 "$HOME" | tail -n 1)
    if (($2 > free - kept)); then
        command fallocate -l $((free > kept ? free - kept : 4096)) "$3"
        echo "fallocate: fallocate failed: No space left on device" >&2
        return 1
    fi
    command fallocate "$@"
}
left() { df --output=avail -B1024 "$HOME" | tail -n 1 | tr -d ' '; }
empty() { rm -f -- "$FILLER" "$FILLER".*; }

failed=0
bad() { echo "fill_test: $*"; failed=1; }

fill_disk 0 2>/dev/null || bad "leave 0: it says it could not"
! dd if=/dev/zero of="$HOME/probe" bs=64k count=1 status=none 2>/dev/null || bad "leave 0: $(left) KiB free, more can be written"

# setup(), on a full disk: the script runs and what it says can be read.
dd if=/dev/zero of="$HOME/probe2" bs=4k status=none 2>/dev/null
mkdir -p "$T" 2>/dev/null
printf '#!/bin/sh\necho "said on a full disk"\nexit 7\n' >"$work/run/stub"
chmod +x "$work/run/stub"
SETUP=$work/run/stub
setup >/dev/null 2>&1
[[ $? == 7 ]] || bad "setup on a full disk does not give the script's exit"
said "said on a full disk" || bad "setup on a full disk loses what the script said"

empty
rm -f -- "$HOME/probe" "$HOME/probe2"
fill_disk 3072 2>/dev/null || bad "leave 3072: it says it could not"
(($(left) >= 2800 && $(left) <= 3300)) || bad "leave 3072: $(left) KiB free"
empty
kept=$((1024 * 1024 * 1024)) # no allocation succeeds
! fill_disk 0 2>/dev/null || bad "a disk that was not filled passes"
[[ -z $(ls "$HOME"/island-filler* 2>/dev/null) ]] || bad "a filler stays after a failure"

((failed)) || echo "fill_test: ok"
exit "$failed"
