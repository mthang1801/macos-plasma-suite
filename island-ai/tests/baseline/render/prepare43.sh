#!/usr/bin/env bash
# Build a test disk from the verified live root and an offline set of signed RPMs.
set -euo pipefail
umask 077
export LC_ALL=C
[[ $# == 3 && ! -e $3 && ! -L $3 ]] || { echo "Usage: $0 live43.iso rpm-directory new-disk.raw" >&2; exit 2; }
here=$(cd -- "$(dirname -- "$0")" && pwd)
iso=$(realpath -e -- "$1")
rpms=$(realpath -e -- "$2")
disk=$(realpath -m -- "$3")
[[ $iso != *,* && -f $iso && -d $rpms ]]
[[ $(sha256sum < "$iso") == 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab* ]]
work=$(mktemp -d /var/tmp/island-install.XXXXXXXX)
trap 'rm -r -- "$work"' EXIT
cd "$work"
mkdir pkgs
cp "$here/f43.sha256" pkgs/manifest
while read -r digest rpm; do
    [[ $rpm =~ ^[a-zA-Z0-9_.+-]+\.rpm$ && $digest =~ ^[0-9a-f]{64}$ ]]
    cp -- "$rpms/$rpm" pkgs/
done < pkgs/manifest
(cd pkgs && sha256sum --quiet --check manifest && rpmkeys --checksig ./*.rpm > ../signatures)
genisoimage -quiet -R -iso-level 3 -V ISLAND_RPMS -o packages.iso pkgs
mkdir -p overlay/var/lib/dracut/hooks/pre-pivot
cp "$here/install-hook.sh" overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
cp "$here/install-guest.sh" overlay/island-install.sh
isoinfo -R -i "$iso" -x /boot/x86_64/loader/linux > kernel
isoinfo -R -i "$iso" -x /boot/x86_64/loader/initrd > initrd
truncate -s %4 initrd
(cd overlay && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) >> initrd
truncate -s 22G guest.raw
mkfs.ext4 -q -L ISLAND43 guest.raw
args='root=live:CDLABEL=Fedora-KDE-Live-43 rd.live.image island.prepare=43 systemd.unit=multi-user.target systemd.getty_auto=no systemd.mask=serial-getty@ttyS0.service console=tty0 console=ttyS0,115200'
ulimit -c 0
timeout 720 nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
    -machine q35,accel=kvm -cpu host -smp 2 -m 8192 -nic none \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -device virtio-vga -display none -monitor none -serial file:console.log \
    -drive "file=$iso,format=raw,media=cdrom,readonly=on" \
    -drive file=packages.iso,format=raw,media=cdrom,readonly=on \
    -drive file=guest.raw,format=raw,if=virtio \
    -kernel kernel -initrd initrd -append "$args" </dev/null
grep -a 'ISLAND_BUILD' console.log
grep -aq 'ISLAND_BUILD ready' console.log || { grep -aE "unpack|error|failed|ISLAND_BUILD|^cp:|^restorecon:" console.log | tail -20 >&2; exit 1; }
chmod 400 guest.raw
mv -nT guest.raw "$disk"
[[ ! -e guest.raw ]]
