#!/usr/bin/env bash
# What the throwaway guest needs from root before its user logs in: the tools
# disk, sudo for the steps, the ports of the results, and a network that leads
# nowhere but to a stand-in of the Google hosts.
set -u
[[ $EUID == 0 && $0 == /run/island/root.sh && $(systemd-detect-virt --vm) == kvm ]] || exit 1
grep -qw island.installed=1 /proc/cmdline || exit 1

mkdir -p /run/island-tools
mount -o ro LABEL=ISLANDTOOLS /run/island-tools || echo "ISLAND_NOTE root: no tools disk" >/dev/ttyS0

echo 'liveuser ALL=(ALL) NOPASSWD: ALL' >/etc/sudoers.d/island-trial
chmod 440 /etc/sudoers.d/island-trial

modprobe virtio_console 2>/dev/null
modprobe uinput 2>/dev/null
udevadm settle
chown liveuser /dev/ttyS0 /dev/virtio-ports/island.art

# 93.184.216.34 counts as a public address to the helper's proxy, which refuses
# private ones. There is no network card: it goes nowhere but to this guest.
ip link add island0 type dummy
ip addr add 93.184.216.34/32 dev island0
ip link set island0 up
# Names are answered by a server of the guest, not by /etc/hosts: the proxy takes
# a plain IPv4 address only, which a hosts entry does not give it.
systemctl mask --runtime --now systemd-resolved.service
rm -f /etc/resolv.conf
echo 'nameserver 127.0.0.1' >/etc/resolv.conf
systemd-run --quiet --collect --unit=island-trial-dns -- /run/island/bin/trial dns 127.0.0.1:53 93.184.216.34
systemd-run --quiet --collect --unit=island-trial-upstream -- /run/island/bin/trial upstream 93.184.216.34:443
