#!/usr/bin/env bash
# Never operate on the developer's session.
set -euo pipefail
[[ $EUID != 0 && $0 == /run/island/session.sh && -d /run/island/plasmoids ]] || exit 2
grep -qw 'island.test=1' /proc/cmdline || exit 2
[[ $(systemd-detect-virt --vm) == kvm ]] || exit 2
exec > >(systemd-cat -t island-test -p warning) 2>&1
trap 'echo ISLAND_FAIL guest-setup-or-sampling' ERR
export LC_ALL=C.UTF-8
echo "ISLAND_STAGE desktop $XDG_SESSION_TYPE ${MACOS_GLASS_SANDBOX:-unset} $(plasmashell --version)"
[[ $XDG_SESSION_TYPE == wayland && ${MACOS_GLASS_SANDBOX:-0} == 1 ]]
if [[ -d /run/island/Island/Probe ]]; then
    release=$(awk -F= '$1=="VERSION_ID" {print $2}' /etc/os-release)
    stack=$(rpm -q --qf '%{VERSION} ' plasma-workspace plasma-desktop kwin qt6-qtdeclarative)
    echo "ISLAND_STACK $release ${stack% }"
    case "$release ${stack% }" in
        '43 6.7.6 6.7.6 6.7.6 6.10.3')
            grep -qw 'root=LABEL=ISLAND43' /proc/cmdline
            [[ $(findmnt -n -o FSTYPE /) == ext4 && $(getenforce) == Enforcing ]]
            for unit in dbus-broker systemd-logind sddm; do
                systemctl is-active --quiet "$unit.service"
            done
            pgrep -u "$UID" -x kwin_wayland >/dev/null
            wayland=$(rpm -q --qf '%{VERSION}' libwayland-server)
            echo "ISLAND_HEALTH ext4 enforcing dbus logind sddm kwin $wayland" ;;
        '45 6.8.1 6.8.1 6.8.1 6.11.2') ;;
        *) echo 'ISLAND_FAIL version-mismatch'; exit 1 ;;
    esac
fi
if [[ -f /run/island/swap ]]; then
    awk '$1=="/dev/vda" {print "ISLAND_SWAP", $3, $4, $5; seen=1} END {exit !seen}' /proc/swaps
fi
memory_snapshot() {
    awk '/^MemAvailable:/ {available=$2} /^SwapTotal:/ {total=$2}
        /^SwapFree:/ {print "ISLAND_MEMORY", available, total-$2}' /proc/meminfo
    awk '/^full / {split($2, pair, "="); print "ISLAND_PRESSURE", pair[2]}' /proc/pressure/memory
}
memory_snapshot
plugin="$HOME/.local/share/plasma/plasmoids/com.macosglass.island"
mkdir -p "$(dirname "$plugin")"
cp -r /run/island/plasmoids/island "$plugin"
read -r bootwait < /run/island/bootwait
echo "ISLAND_STAGE bootwait $bootwait"
sleep "$bootwait"
memory_snapshot
busctl --timeout=90s --user call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s '
const panel = new Panel("org.kde.panel");
panel.location = "top";
panel.height = 36;
panel.addWidget("org.kde.plasma.panelspacer");
panel.addWidget("com.macosglass.island");
panel.addWidget("org.kde.plasma.panelspacer");'
echo "ISLAND_STAGE panel"
memory_snapshot
pid=$(pgrep -u "$UID" -x plasmashell)
[[ $pid =~ ^[0-9]+$ ]]
echo "ISLAND_PID $pid $(getconf CLK_TCK)"
while [[ -r /proc/$pid/stat ]]; do
    read -ra stat < "/proc/$pid/stat"
    stamp=${EPOCHREALTIME/./}
    memory=$(awk '/^Pss:/ {pss=$2} /^MemAvailable:/ {available=$2}
        /^full / {split($2, pair, "="); print pss, available, pair[2]}' \
        "/proc/$pid/smaps_rollup" /proc/meminfo /proc/pressure/memory)
    echo "ISLAND_SAMPLE $stamp $((stat[13]+stat[14])) $memory"
    sleep 1
done
echo ISLAND_FAIL plasmashell-exited
