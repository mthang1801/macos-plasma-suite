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
trial() {
    echo "CHAT_RUN $1 $2"
    WINDOW_BUS="$address" /run/island/windowprobe "$1" "$2"
    # Let the journal drain this window before emitting the next marker.
    sleep 1
}
if [[ -f /run/island/order ]]; then
    order=$(< /run/island/order)
    case $order in
        pilot|soak)
            export WINDOW_BUS="$address"
            # At session startup the PowerDevil D-Bus name can still be absent.
            for _ in {1..20}; do
                systemctl --user is-active --quiet plasma-powerdevil.service && break
                sleep 1
            done
            systemctl --user is-active --quiet plasma-powerdevil.service
            /usr/bin/kde-inhibit --power --screenSaver /usr/bin/bash /run/island/soak.sh "$order"
            echo CHAT_END
            exit 0 ;;
        ab) modes=(immediate static framed) ;;
        ba) modes=(framed static immediate) ;;
        *) echo CHAT_FAIL order; exit 1 ;;
    esac
    echo "CHAT_ORDER $order"
    # Avoid measuring the desktop's initial welcome and package scans.
    sleep 12
    for mode in "${modes[@]}"; do trial software "$mode"; done
else
    for api in opengl software; do
        for mode in static stream; do trial "$api" "$mode"; done
    done
fi
echo CHAT_END
