#!/usr/bin/env bash
set -euo pipefail
[[ $EUID == 0 && $0 == /run/island/network.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw 'island.interactive=1' /proc/cmdline
trap 'echo "ISLAND_TRIAL network-blocked" >/dev/ttyS0; systemctl --no-block poweroff' ERR
# Ephemeral guest output only. DHCP, QEMU DNS and public HTTPS.
nft -f - <<'RULES'
table inet island_trial {
 chain out {
  type filter hook output priority 0; policy drop;
  oifname "lo" accept
  udp sport 68 udp dport 67 accept
  ip daddr 10.0.2.3 meta l4proto { udp, tcp } th dport 53 accept
  ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 } reject
  meta nfproto ipv4 tcp dport 443 accept
  reject
 }
}
RULES
chmod 600 /dev/ttyS0
chown 1000 /dev/ttyS0
echo 'ISLAND_TRIAL network' >/dev/ttyS0
# The scripted agent has no network card and no browser.
if grep -qw 'island.demo=1' /proc/cmdline; then exit 0; fi
# The Live ISO's Firefox 143 crashes on KWin 6.7.6 Wayland color management.
# Upgrade only the disposable snapshot, using signed local packages before login.
grep -qw 'root=LABEL=ISLAND43' /proc/cmdline
trap 'echo "ISLAND_TRIAL browser-blocked" >/dev/ttyS0; systemctl --no-block poweroff' ERR
dnf5 -y --releasever=43 --disable-repo='*' --setopt=install_weak_deps=False \
    --setopt=localpkg_gpgcheck=True install /run/island/browser/*.rpm >/dev/null
[[ $(rpm -q --qf '%{VERSION}' firefox) == 161.0 ]]
echo 'ISLAND_TRIAL firefox-installed' >/dev/ttyS0
