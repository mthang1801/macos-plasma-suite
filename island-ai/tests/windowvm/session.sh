#!/usr/bin/env bash
# Runs exclusively on the temporary snapshot in the Fedora guest.
set -euo pipefail
[[ $EUID != 0 && $0 == /run/island/session.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw 'island.window=1' /proc/cmdline
grep -qw 'root=LABEL=ISLAND43' /proc/cmdline
exec > >(systemd-cat -t island-window -p warning) 2>&1
trap 'echo WINDOW_FAIL line "$LINENO"' ERR
export LC_ALL=C.UTF-8
stack=$(rpm -q --qf '%{VERSION} ' plasma-workspace plasma-desktop kwin qt6-qtdeclarative)
echo "WINDOW_STACK $XDG_SESSION_TYPE ${stack% }"
[[ $XDG_SESSION_TYPE == wayland && $stack == '6.7.6 6.7.6 6.7.6 6.10.3 ' ]]
[[ $(getenforce) == Enforcing && $(findmnt -n -o FSTYPE /) == ext4 ]]
[[ $(awk -F= '$1=="VERSION_ID" {print $2}' /etc/os-release) == 43 ]]
sleep 6
busctl --timeout=30s --user call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s '
const panel = new Panel("org.kde.panel");
panel.location = "top";
panel.height = 36;
panel.addWidget("org.example.islandcatalog");
if (panels().length < 2) throw new Error("one panel");'
sleep 4
/run/island/windowprobe
command -v dbus-daemon >/dev/null
coproc PRIVATE_BUS { exec dbus-daemon --config-file=/run/island/private.conf --nofork --print-address; }
broker=$PRIVATE_BUS_PID
trap 'kill "$broker" 2>/dev/null || :; wait "$broker" || :' EXIT
read -r -t 5 address <&"${PRIVATE_BUS[0]}"
[[ $address == unix:* ]]
WINDOW_BUS="$address" /run/island/windowprobe
kill "$broker"
wait "$broker" || :
trap - EXIT
echo WINDOW_END
