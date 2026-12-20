#!/usr/bin/bash
set -eu
[[ $0 == /run/island/ports.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw island.acp=isolated /proc/cmdline
echo 'ISLAND_ACP kde=devices' >/dev/ttyS0
chown 1000 /dev/ttyS0
chmod 600 /dev/ttyS0
modprobe virtio_console
shopt -s nullglob
for _ in {1..80}; do
    names=(/sys/class/virtio-ports/vport*/name)
    (( ${#names[@]} == 60 )) && break
    sleep .15
done
echo "ISLAND_ACP devices=${#names[@]}" >/dev/ttyS0
count=0
for namefile in "${names[@]}"; do
    name=$(<"$namefile")
    [[ $name =~ ^lane([1-9]|[1-5][0-9]|60)$ ]] || continue
    port=${namefile%/name}
    dev=/dev/${port##*/}
    [[ -c $dev ]] || continue
    chown 1000 "$dev"
    chmod 600 "$dev"
    ln -s "$dev" "/run/island/$name"
    ((count+=1))
done
echo "ISLAND_ACP ports=$count" >/dev/ttyS0
[[ $count == 60 ]]
echo 'ISLAND_ACP kde=ports' >/dev/ttyS0
