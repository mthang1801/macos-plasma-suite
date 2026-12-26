#!/usr/bin/env bash
# The installed product in a VM with real Plasma (plan task 9, spec step 3).
#
#   run.sh ISO DISK GROUP [STEP...]
#   run.sh --list
#
# ISO and DISK as for interactive/run.sh: the Fedora 43 KDE Live image and a
# guest disk of tests/baseline/render/prepare43.sh, which stays unchanged (an
# overlay of it is written). GROUP: life (A), desktop (B), setup and broken (C;
# "C" runs both), numbers (D), slow (the release after 30 minutes), or all
# (all six groups, numbers alone). STEP names
# one or more steps of the group. "install" and "qml-errors" always run.
#
# One line per step comes back over the serial line, then one verdict. Journals,
# pictures and the guest's log are left in $RESULTS (default: a new folder under
# /var/tmp, named at the end). Nothing of the host is used but qemu, the Go
# toolchain that builds island-ai, and its two modules.
#
# ISLAND_PREPARE_ONLY=1 starts no VM: it builds what would go into one, builds
# island-ai from the tools disk alone, and removes it all again.
set -euo pipefail
umask 077
ulimit -c 0
export GOWORK=off GOPROXY=off GONOPROXY=none CGO_ENABLED=0 GOMAXPROCS=4

here=$(cd "$(dirname "$0")" && pwd)
repo=$(realpath "$here/../../../../..")
list=$here/steps.list
# shellcheck source=pack.sh
. "$here/pack.sh"
# shellcheck source=watch.sh
. "$here/watch.sh"

usage() { sed -n '2,/^set -euo/p' "$here/run.sh" | sed '$d; s/^# \?//' >&2; exit 2; }
die() { echo "run.sh: $*" >&2; exit 2; }

[[ ${1:-} != --list ]] || { grep -v '^#' "$list" | grep .; exit 0; }
(($# >= 3)) || usage
case $3 in
    A) group=life ;;
    B) group=desktop ;;
    D) group=numbers ;;
    *) group=$3 ;;
esac
iso=$(realpath -e "$1")
disk=$(realpath -e "$2")
shift 3
steps=("$@")

case $group in
    all) groups=(life desktop setup broken slow numbers) ;;
    C) groups=(setup broken) ;;
    life | desktop | setup | broken | numbers | slow) groups=("$group") ;;
    *) die "no group '$group'" ;;
esac
((${#groups[@]} == 1 || ${#steps[@]} == 0)) || die "steps belong to one group"
for step in "${steps[@]}"; do
    grep -qE "^$group [0-9] ${step//./\\.}\$" "$list" || die "no step '$step' in group $group"
done

[[ -f $disk && $disk != *,* ]] || die "not a guest disk: $disk"
[[ $EUID != 0 && -w /dev/kvm ]] || die "needs /dev/kvm, and not root"
for tool in qemu-system-x86_64 qemu-img isoinfo cpio mkfs.ext4 blkid go; do
    command -v "$tool" >/dev/null || die "$tool is missing"
done
[[ $(blkid -p -s LABEL -o value "$disk") == ISLAND43 ]] || die "not a guest disk: $disk"
[[ -n ${ISLAND_CHECKED:-} ]] ||
    [[ $(sha256sum <"$iso") == 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab* ]] ||
    die "not the Fedora KDE 43 Live image: $iso"

work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-installed.XXXXXXXX")
vm='' children=()
cleanup() {
    trap '' INT TERM HUP
    local pid
    for pid in "${children[@]}"; do kill -TERM "$pid" 2>/dev/null || :; done
    stop_vm
    wait 2>/dev/null || :
    chmod -R u+w -- "$work" 2>/dev/null || :
    rm -r -- "$work"
    if [[ -n ${made_results:-} ]]; then rmdir -- "$made_results" 2>/dev/null || :; fi
}
stop_vm() {
    [[ -n $vm ]] || return 0
    kill -KILL "$vm" 2>/dev/null || :
    wait "$vm" 2>/dev/null || :
    vm=
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

start_results() {
    if [[ -n ${RESULTS:-} ]]; then
        results=$RESULTS
        mkdir -p "$results"
    else
        made_results=$(mktemp -d "${TMPDIR:-/var/tmp}/island-results.XXXXXXXX")
        results=$made_results
    fi
}

goroot=$(cd "$repo/island-ai" && GOTOOLCHAIN=auto go env GOROOT)
go=$goroot/bin/go

# The guest has no Go: the toolchain that builds here, island-ai's modules and a
# warm build cache go there on a disk of their own.
make_tools() { # image
    local stage=$work/tools cache module
    cache=$(cd "$repo/island-ai" && GOTOOLCHAIN=auto go env GOMODCACHE)
    mkdir -p "$stage/go" "$stage/gomod" "$stage/gocache"
    (cd "$goroot" && tar -cf - --exclude=./test --exclude=./api --exclude=./doc --exclude=./misc .) | tar -xf - -C "$stage/go"
    for module in github.com/godbus/dbus/v5@v5.2.4 golang.org/x/sys@v0.27.0; do
        mkdir -p "$stage/gomod/${module%/*}" "$stage/gomod/cache/download/${module%@*}"
        cp -r "$cache/$module" "$stage/gomod/$module"
        cp -r "$cache/cache/download/${module%@*}/@v" "$stage/gomod/cache/download/${module%@*}/"
    done
    GOTOOLCHAIN=local GOCACHE=$stage/gocache GOMODCACHE=$stage/gomod GOFLAGS=-mod=readonly \
        "$go" -C "$repo/island-ai" build -p 4 -trimpath -buildvcs=false -o "$work/prewarm" ./cmd/island-ai
    rm -f -- "$work/prewarm"
    chmod -R a+rX -- "$stage" # the guest reads it as its own user
    mkfs.ext4 -q -F -L ISLANDTOOLS -d "$stage" "$1" "$(($(du -sm "$stage" | cut -f1) * 5 / 4 + 64))M"
    chmod -R u+w -- "$stage"
    rm -r -- "$stage"
}

if [[ -n ${ISLAND_TOOLS:-} ]]; then
    tools=$ISLAND_TOOLS
else
    echo "Building the tools disk..." >&2
    tools=$work/tools.img
    make_tools "$tools"
fi

# Several groups: one run of this script each, a few at a time.
if ((${#groups[@]} > 1)); then
    if [[ -n ${ISLAND_PREPARE_ONLY:-} ]]; then
        for one in "${groups[@]}"; do
            ISLAND_TOOLS=$tools ISLAND_CHECKED=1 "$here/run.sh" "$iso" "$disk" "$one"
        done
        exit 0
    fi
    start_results
    jobs=$(awk '/^MemAvailable:/ {n = int($2 / 1024 / 1024 / 5.5); print n > 3 ? 3 : n < 1 ? 1 : n}' /proc/meminfo)
    echo "Running ${groups[*]}, $jobs at a time." >&2
    failed=0
    for one in "${groups[@]}"; do
        if [[ $one == numbers ]] || ((${#children[@]} >= jobs)); then
            for pid in "${children[@]}"; do wait "$pid" || failed=1; done
            children=()
        fi
        ISLAND_TOOLS=$tools ISLAND_CHECKED=1 RESULTS=$results/$one "$here/run.sh" "$iso" "$disk" "$one" &
        children+=($!)
    done
    for pid in "${children[@]}"; do wait "$pid" || failed=1; done
    children=()
    echo
    verdicts=()
    for one in "${groups[@]}"; do verdicts+=("$results/$one/verdict"); done
    cat "${verdicts[@]}"
    same_product "${verdicts[@]}" || die "groups disagree on the product"
    echo "Results: $results"
    exit "$failed"
fi

awk '/^MemAvailable:/ {ok = $2 >= 6291456} END {exit !ok}' /proc/meminfo || die "less than 6 GiB of memory is free"

limit=${LIMIT:-1500}
[[ $group != slow ]] || limit=${LIMIT:-4600}

# What the guest gets in its initrd: the parts of the repository that a user's
# checkout has, the stand-ins, and the trial itself.
fixture=$work/overlay/fixture
mkdir -p "$work/overlay/var/lib/dracut/hooks/pre-pivot" "$fixture"/{repo/island-ai,bin,driver}
cp "$here/pre-pivot.sh" "$work/overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh"
cp "$here"/{session.sh,root.sh,console.sh,lib.sh,journal.awk,popups.js,steps.list,steps-*.sh} "$fixture/"
cp -r "$here/driver/." "$fixture/driver/"
cp -r "$repo/scripts" "$repo/shared" "$repo/plasmoids" "$fixture/repo/"
cp -r "$repo/island-ai"/{ui,cmd,internal,dist,go.mod,go.sum} "$fixture/repo/island-ai/"
build() { GOTOOLCHAIN=local "$go" -C "$repo/island-ai" build -p 4 -trimpath -buildvcs=false "$@"; }
build -o "$fixture/bin/agy" ./tests/agyvm/kde/installed
build -ldflags '-X main.version=9.9.2' -o "$fixture/bin/agy-new" ./tests/agyvm/kde/installed
build -ldflags '-X main.version=9.9.3 -X main.flaw=noimage' -o "$fixture/bin/agy-bad" ./tests/agyvm/kde/installed
build -o "$fixture/bin/trial" ./tests/agyvm/kde/installed/trial

(
    cd "$work"
    isoinfo -R -i "$iso" -x /boot/x86_64/loader/linux >kernel
    isoinfo -R -i "$iso" -x /boot/x86_64/loader/initrd >initrd.iso
    truncate -s %4 initrd.iso
)
# The overlay lives as long as this run: the second boot of "broken" needs it.
qemu-img create -q -f qcow2 -b "$disk" -F raw "$work/disk.qcow2"

words='root=LABEL=ISLAND43 rw island.installed=1 systemd.mask=serial-getty@ttyS0.service console=tty0 quiet'
screens=1
if [[ $group == desktop ]]; then
    screens=2
    words+=' video=Virtual-2:1280x800@60e' # the second screen counts as plugged in
fi

if [[ -n ${ISLAND_PREPARE_ONLY:-} ]]; then
    check=$work/check
    mkdir -p "$check"
    debugfs -R "rdump / $check" "$tools" >/dev/null 2>&1
    GOTOOLCHAIN=local GOFLAGS=-mod=readonly GOMODCACHE=$check/gomod GOCACHE=$check/gocache \
        "$check/go/bin/go" -C "$fixture/repo/island-ai" build -p 4 -trimpath -buildvcs=false \
        -o "$check/island-ai" ./cmd/island-ai
    : >"$check/overlay.cpio"
    pack_overlay "$work/overlay" "$check/overlay.cpio" "${groups[0]}" 1 "${steps[@]}"
    echo "prepared: group $group; tools disk $(du -m "$tools" | cut -f1) MiB, initrd $(du -cm "$work/initrd.iso" "$check/overlay.cpio" | tail -n 1 | cut -f1) MiB; island-ai builds from the tools disk"
    exit 0
fi

commit=$(git -C "$repo" rev-parse HEAD)
dirty=0
changes=$(git --no-optional-locks -C "$repo" status --porcelain --untracked-files=normal)
[[ -z $changes ]] || dirty=1
chmod -R a+rX -- "$work/overlay"
hash=$(fixture_hash "$work/overlay")
start_results
echo "ISLAND_PRODUCT commit=$commit dirty=$dirty sha256=$hash" | tee "$results/lines"
cut=0
boot() { # stage
    local status=$results/status$1
    cp "$work/initrd.iso" "$work/initrd"
    pack_overlay "$work/overlay" "$work/initrd" "$group" "$1" "${steps[@]}"
    : >"$status"
    (cd "$work" && exec nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
        -machine q35,accel=kvm -global ICH9-LPC.disable_s3=0 -cpu host -smp 2 -m 4608 \
        -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
        -device "virtio-vga,max_outputs=$screens" -device qemu-xhci -device usb-tablet -display none -monitor none \
        -serial "file:$status" \
        -device virtio-serial-pci -chardev "file,id=art,path=art$1.tar" -device virtserialport,chardev=art,name=island.art \
        -drive file=disk.qcow2,format=qcow2,if=virtio -drive "file=$tools,format=raw,if=virtio,readonly=on" \
        -kernel kernel -initrd initrd -append "$words") &
    vm=$!
    watch_guest "$status" "$results/lines" "$limit"
    stop_vm
    if [[ -s $work/art$1.tar ]]; then
        mkdir -p "$results/boot$1"
        tar --ignore-zeros --no-same-owner -xf "$work/art$1.tar" -C "$results/boot$1" || echo "ISLAND_NOTE host: results of boot $1 are cut off"
    fi
}

echo "== group $group: ${steps[*]:-all steps} (stops after $limit s)"
wanted() { ((${#steps[@]} == 0)) || [[ " ${steps[*]} " == *" $1 "* ]]; }
next_boot() { # stage, after a power cut
    if ((cut)); then
        cut=0
        boot "$1"
    else
        echo "ISLAND_NOTE host: the power was not cut; no boot $1" | tee -a "$results/lines"
    fi
}
boot 1
if [[ $group == setup ]] && wanted new-login && grep -qx ISLAND_END "$results/lines"; then
    boot 2
fi
if [[ $group == broken ]]; then
    if wanted power-off || wanted power-off-replaced; then next_boot 2; fi
    if wanted power-off-replaced; then next_boot 3; fi
fi

ok=1
"$here/verdict.sh" "$list" "$results/lines" "$group" "${steps[@]}" | tee "$results/verdict" || ok=0
sed "s/^/  /" "$here/not-tried.txt"
echo "Results: $results"
((ok))
