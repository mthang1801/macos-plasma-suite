#!/usr/bin/env bash
# Runs exclusively on the temporary snapshot in the Fedora guest.
set -euo pipefail
[[ $EUID != 0 && $0 == /run/island/session.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw 'island.window=1' /proc/cmdline
grep -qw 'root=LABEL=ISLAND43' /proc/cmdline
exec > >(systemd-cat -t island-chat -p warning) 2>&1
trap 'echo CHAT_FAIL line "$LINENO"' ERR
export LC_ALL=C.UTF-8
stack=$(rpm -q --qf '%{VERSION} ' plasma-workspace plasma-desktop kwin qt6-qtdeclarative)
echo "CHAT_STACK $XDG_SESSION_TYPE ${stack% }"
[[ $XDG_SESSION_TYPE == wayland && $stack == '6.7.6 6.7.6 6.7.6 6.10.3 ' ]]
[[ $(getenforce) == Enforcing && $(findmnt -n -o FSTYPE /) == ext4 ]]
[[ $(awk -F= '$1=="VERSION_ID" {print $2}' /etc/os-release) == 43 ]]
sleep 6
command -v dbus-daemon >/dev/null
coproc PRIVATE_BUS { exec dbus-daemon --config-file=/run/island/private.conf --nofork --print-address; }
broker=$PRIVATE_BUS_PID
trap 'kill "$broker" 2>/dev/null || :; wait "$broker" || :' EXIT
read -r -t 5 address <&"${PRIVATE_BUS[0]}"
[[ $address == unix:* ]]
for api in opengl software; do
    for mode in static stream; do
        echo "CHAT_RUN $api $mode"
        WINDOW_BUS="$address" /run/island/windowprobe "$api" "$mode"
        # Let the guest journal drain this window before emitting the next marker.
        sleep 1
    done
done
echo CHAT_END
