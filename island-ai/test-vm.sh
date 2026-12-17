#!/usr/bin/env bash
# P0.2 only. Supply a trusted, disposable Fedora KDE raw image with the
# baseline already staged. No host directories, guest agent or networking.
set -euo pipefail
umask 077
if (( $# < 2 || $# > 3 )) || [[ ${3-} != "" && ${3-} != --probe ]]; then
    echo "Usage: $0 low|reduced|standard|normal /path/to/fedora-kde.raw [--probe]" >&2
    exit 2
fi
case $1 in
    low)      mib=2048 ;;
    reduced)  mib=3072 ;;
    standard) mib=4096 ;;
    normal)   mib=8192 ;;
    *) exit 2 ;;
esac
disk=$(realpath -e -- "$2")
[[ -f $disk && -r $disk && $disk == *.raw && $disk != *,* ]] || exit 2
# Cap snapshot growth and prohibit core dumps.
ulimit -c 0
ulimit -f 1048576
work=$(mktemp -d /tmp/island-vm.XXXXXXXX)
trap 'rm -r -- "$work"' EXIT
display=(-display "gtk,gl=off")
if [[ ${3-} == --probe ]]; then
    display=(-S -display none -qmp stdio)
fi
TMPDIR="$work" qemu-system-x86_64 -no-user-config -nodefaults \
    -machine q35,accel=kvm -cpu host -smp 2 -m "$mib" -nic none \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -device virtio-vga -drive "file=$disk,format=raw,if=virtio,snapshot=on" \
    -monitor none -serial none "${display[@]}"
