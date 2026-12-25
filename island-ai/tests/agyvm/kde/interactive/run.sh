#!/usr/bin/env bash
# P0.5M. Supply a clean disk built by tests/baseline/render/prepare43.sh.
set -euo pipefail
umask 077
ulimit -c 0
export GOWORK=off GOPROXY=off GONOPROXY=none CGO_ENABLED=0 GOMAXPROCS=2
[[ $EUID != 0 && -w /dev/kvm && ($# == 3 || $# == 4) && ($3 == check || $3 == voice || $3 == manual || $3 == media || $3 == demo || $3 == history-check) ]]
used=${4:-0}
# demo and history-check talk to our scripted agent (kernel word island.demo=1):
# no CLI, account, network, browser or download.
scripted=0
if [[ $3 == demo || $3 == history-check ]]; then scripted=1; fi
[[ $used =~ ^[0-4]$ && ($3 == manual || $used == 0 || ($3 == media && $used -le 2)) ]]
awk '/^MemAvailable:/ {ok=$2>=7864320} END {exit !ok}' /proc/meminfo
iso=$(realpath -e "$1")
disk=$(realpath -e "$2")
[[ -f $disk && $disk != *,* && $(blkid -p -s LABEL -o value "$disk") == ISLAND43 ]]
[[ $(sha256sum < "$iso") == 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab* ]]
here=$(cd "$(dirname "$0")" && pwd)
browser=$(dirname "$disk")/browser
((scripted)) || "$here/../../../baseline/render/fetch43.sh" "$browser" --trial-browser
repo=$(realpath "$here/../../../../..")
work=$(mktemp -d /var/tmp/island-trial.XXXXXXXX)
vm=
stop=TERM
cleanup() {
    if [[ -n $vm ]]; then kill -"$stop" "$vm" 2>/dev/null || :; wait "$vm" 2>/dev/null || :; fi
    rm -r -- "$work"
}
trap cleanup EXIT
cd "$work"
mkdir -p overlay/var/lib/dracut/hooks/pre-pivot overlay/fixture/{plasmoids,scripts}
cp "$here/pre-pivot.sh" overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
cp "$here"/{network.sh,session.sh} overlay/fixture/
if ((!scripted)); then
    mkdir overlay/fixture/browser
    while read -r _ package; do
        cp -- "$browser/$package" overlay/fixture/browser/
    done < "$here/browser.sha256"
    (cd overlay/fixture/browser && sha256sum --quiet --check "$here/browser.sha256" && rpmkeys --checksig ./*.rpm >/dev/null)
fi
cp -r "$repo/plasmoids/island" overlay/fixture/plasmoids/
cp -r "$repo/shared" overlay/fixture/
cp "$repo/scripts/sync-shared.sh" overlay/fixture/scripts/
bash overlay/fixture/scripts/sync-shared.sh island
ui=overlay/fixture/plasmoids/island/contents/ui
[[ -f "$ui/AiResizeModel.qml" && -f "$ui/AiResizeHandles.qml" ]] || {
    echo "missing AiResizeModel.qml or AiResizeHandles.qml in $ui" >&2
    exit 1
}
for req in TrialChat.qml AgentPanel.qml AiDraft.js; do
    [[ -f "$here/$req" ]] || { echo "missing $req in $here" >&2; exit 1; }
    cp -- "$here/$req" "$ui/"
done
(
    shopt -s nullglob
    for f in "$here"/Ai*.{qml,js}; do
        if [[ -f "$f" ]]; then cp -- "$f" "$ui/"; fi
    done
)
bash "$here/../overlay-ui.sh" "$ui"
# Without this rule the overlay covers the file dialog.
grep -q 'activeFocusItem === null ? LayerShell.Window.LayerBottom' "$ui/IslandMorphWindow.qml"
open_ai_tab() {
    sed -i '/property string activeTab:/a\    Timer { interval: 8500; running: true; onTriggered: root.openTab("ai") }' "$ui/main.qml"
}
display=gtk,gl=off
limit=3000
extra_cmdline=""
if [[ $3 == check ]]; then
    display=none
    limit=135
    touch overlay/fixture/smoke
    open_ai_tab
    sed -i 's/readonly property bool smoke: false/readonly property bool smoke: true/' "$ui/TrialChat.qml"
elif [[ $3 == voice ]]; then
    # qemu gets no audio device. The guest plays the sample as its microphone.
    display=none
    limit=110
    "$here/../media/make-samples.sh" overlay/fixture/samples
    extra_cmdline=" island.voice=1"
elif [[ $3 == media ]]; then
    "$here/../media/make-samples.sh" overlay/fixture/samples
    extra_cmdline=" island.media=1"
elif [[ $3 == manual ]]; then
    "$here/../media/make-samples.sh" overlay/fixture/samples
    # The history stays readable after the worker's 40 minutes.
    limit=7200
elif [[ $3 == demo ]]; then
    extra_cmdline=" island.demo=1"
    limit=7200
elif [[ $3 == history-check ]]; then
    display=none
    # Seconds since the script began, preparation included. The caller allows
    # 170, and the status still has to be printed.
    limit=160
    extra_cmdline=" island.demo=1"
    # A hung qemu need not heed TERM, and nothing of its VM is kept.
    stop=KILL
    # The step "continue" must then fail: the agent has lost the conversation.
    [[ ${ISLAND_DEMO_FORGET:-} != 1 ]] || extra_cmdline+=" island.forget=1"
    touch overlay/fixture/history
    open_ai_tab
    bash "$here/../history-check/overlay-history.sh" "$ui"
fi
net=()
if ((!scripted)); then
    net=(-netdev user,id=nat,ipv6=off -device virtio-net-pci,netdev=nat)
    # The CLI updates itself. ISLAND_AGY names a kept copy of the pinned version.
    cp -L "${ISLAND_AGY:-$(type -P agy)}" overlay/fixture/agy
    case $(sha256sum <overlay/fixture/agy) in
        93a2c733b736b700109b4efe9455e553fd97727d69f3dd3974cda0229b899a57*) echo 'agy 1.6.1' ;;
        d44ab3fb5911bb0d5cf11ec64b53c6bb5f53d2958b01431c99ab3c3750052fab*) echo 'agy 1.6.2' ;;
        *)
            echo 'agy is not a reviewed version (1.6.1 or 1.6.2). Set ISLAND_AGY to a copy of one.' >&2
            exit 1
            ;;
    esac
    cp -L /etc/pki/tls/certs/ca-bundle.crt overlay/fixture/ca.pem
fi
go -C "$here/../.." build -trimpath -buildvcs=false -o "$work/overlay/fixture/probe" .
chmod -R a+rX overlay
isoinfo -R -i "$iso" -x /boot/x86_64/loader/linux > kernel
isoinfo -R -i "$iso" -x /boot/x86_64/loader/initrd > initrd
truncate -s %4 initrd
(cd overlay && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) >> initrd
export TMPDIR="$work"
nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
    -name "Island AI - Fedora 43 KDE - $3" -machine q35,accel=kvm -cpu host -smp 2 -m 5632 \
    "${net[@]}" \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -device virtio-vga -device qemu-xhci -device usb-tablet -display "$display" -monitor none -serial file:status \
    -drive "file=$disk,format=raw,if=virtio,snapshot=on" -kernel kernel -initrd initrd \
    -append "root=LABEL=ISLAND43 rw island.acp=isolated island.interactive=1 island.used=$used${extra_cmdline} systemd.mask=serial-getty@ttyS0.service console=tty0 quiet" </dev/null &
vm=$!
for ((i=0; i<limit; i++)); do
    sleep 1
    awk '/^MemAvailable:/ {ok=$2>=2097152} END {exit !ok}' /proc/meminfo || { echo 'Host memory reserve low'; exit 1; }
    if [[ $3 == check && -s status ]]; then
        if grep -aqE '^ISLAND_TRIAL (blocked=|failed=|network-blocked|browser-blocked|firefox-exited|firefox-timeout)' status; then
            echo 'KDE trial failed during setup' >&2
            exit 1
        fi
        if grep -aq '^ISLAND_TRIAL smoke-pass' status && grep -aqE '^ISLAND_TRIAL firefox[[:space:]]*$' status; then
            echo 'KDE trial PASS'
            exit 0
        fi
    fi
    if [[ $3 == voice && -s status ]]; then
        if grep -aqE '^ISLAND_VOICE (fail|done)|^ISLAND_TRIAL blocked=' status; then
            grep -a '^ISLAND_VOICE' status
            grep -aq '^ISLAND_VOICE done' status || { echo 'KDE voice failed' >&2; exit 1; }
            echo 'KDE voice PASS'
            exit 0
        fi
    fi
    if [[ $3 == history-check && -s status ]]; then
        if grep -aqE '^ISLAND_TRIAL (blocked=|failed=|network-blocked)' status; then
            break
        fi
        if grep -aq '^ISLAND_TRIAL history-pass' status; then
            grep -a '^ISLAND_TRIAL history' status
            echo 'KDE trial PASS'
            exit 0
        fi
    fi
    if ! kill -0 "$vm" 2>/dev/null; then
        if [[ $3 == history-check ]]; then
            # The status is still to be printed.
            wait "$vm" || echo "qemu ended with status $?" >&2
        else
            wait "$vm"
        fi
        vm=
        [[ $3 == manual || $3 == media || $3 == demo ]] && exit 0
        break
    fi
    [[ $3 != history-check ]] || ((SECONDS < limit)) || break
done
if [[ $3 == history-check ]]; then
    # The guest's disk and this folder are thrown away: say what it said.
    grep -a '^ISLAND_TRIAL' status >&2 || :
    echo 'KDE trial failed' >&2
fi
[[ $3 == manual || $3 == media || $3 == demo ]] || exit 1
