#!/usr/bin/env bash
# The guest's user gets the fixture from the initrd, where every file is root's:
# what it may not read is not there for it. Packed as run.sh packs, under its
# umask, then looked at as the guest sees it.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
umask 077
# shellcheck source=pack.sh
. "$here/pack.sh"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-pack.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
mkdir -p "$work/overlay/fixture/bin" "$work/out"
echo 'echo hi' >"$work/overlay/fixture/session.sh"
cp /usr/bin/true "$work/overlay/fixture/bin/agy"

failed=0
bad() { echo "pack_test: $*"; failed=1; }
pack_overlay "$work/overlay" "$work/initrd" desktop 2 wallet-locked wallet-stopped || bad "packing failed"

# Every folder can be entered, every file read, by one who is neither owner nor
# group; what was a program still is.
list=$(cd "$work/out" && cpio -itv --quiet <"$work/initrd")
closed=$(awk '{m = $1; if (substr(m, 8, 1) != "r" || (substr(m, 1, 1) == "d" && substr(m, 10, 1) != "x")) print $NF}' <<<"$list")
[[ -z $closed ]] || bad "not readable by the guest's user: $(tr '\n' ' ' <<<"$closed")"
awk '$NF ~ /bin\/agy$/ && substr($1, 10, 1) != "x" {exit 1}' <<<"$list" || bad "a program lost its x"
grep -q 'fixture/config$' <<<"$list" || bad "no config"

# And the config says what was asked for, read as session.sh reads it.
(cd "$work/out" && cpio -id --quiet <"$work/initrd")
got=$(
    GROUP='' STAGE='' STEPS=''
    # shellcheck source=/dev/null
    . "$work/out/fixture/config"
    echo "$GROUP|$STAGE|$STEPS"
)
[[ $got == 'desktop|2|wallet-locked wallet-stopped' ]] || bad "config: $got"

# run.sh packs through this and in no other way.
grep -q 'pack_overlay "$work/overlay"' "$here/run.sh" || bad "run.sh does not pack with pack_overlay"
! grep -qE 'cpio .*-o ' "$here/run.sh" || bad "run.sh packs on its own"

# A guest that got no config runs no step: the empty lines between the groups of
# steps.list name none.
ran=$(
    R=$here HOME=$work T=$work
    # shellcheck source=lib.sh
    . "$here/lib.sh"
    tidy() { :; }
    run_step() { echo "[$1.$2]"; }
    run_group "" ""
)
[[ -z $ran ]] || bad "with no config these run: $(tr '\n' ' ' <<<"$ran")"

((failed)) && exit 1
echo "pack_test: ok"
