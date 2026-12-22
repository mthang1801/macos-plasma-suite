#!/usr/bin/env bash
# P0.5M. Supply a clean disk built by tests/baseline/render/prepare43.sh.
set -euo pipefail
umask 077
ulimit -c 0
export GOWORK=off GOPROXY=off GONOPROXY=none CGO_ENABLED=0 GOMAXPROCS=2
[[ $EUID != 0 && -w /dev/kvm && ($# == 3 || $# == 4) && ($3 == check || $3 == voice || $3 == manual || $3 == media) ]]
used=${4:-0}
[[ $used =~ ^[0-4]$ && ($3 == manual || $used == 0 || ($3 == media && $used -le 2)) ]]
awk '/^MemAvailable:/ {ok=$2>=7864320} END {exit !ok}' /proc/meminfo
iso=$(realpath -e "$1")
disk=$(realpath -e "$2")
[[ -f $disk && $disk != *,* && $(blkid -p -s LABEL -o value "$disk") == ISLAND43 ]]
[[ $(sha256sum < "$iso") == 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab* ]]
here=$(cd "$(dirname "$0")" && pwd)
browser=$(dirname "$disk")/browser
"$here/../../../baseline/render/fetch43.sh" "$browser" --trial-browser
repo=$(realpath "$here/../../../../..")
work=$(mktemp -d /var/tmp/island-trial.XXXXXXXX)
vm=
cleanup() {
    if [[ -n $vm ]]; then kill -TERM "$vm" 2>/dev/null || :; wait "$vm" 2>/dev/null || :; fi
    rm -r -- "$work"
}
trap cleanup EXIT
cd "$work"
mkdir -p overlay/var/lib/dracut/hooks/pre-pivot overlay/fixture/{plasmoids,scripts}
cp "$here/pre-pivot.sh" overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
cp "$here"/{network.sh,session.sh} overlay/fixture/
mkdir overlay/fixture/browser
while read -r _ package; do
    cp -- "$browser/$package" overlay/fixture/browser/
done < "$here/browser.sha256"
(cd overlay/fixture/browser && sha256sum --quiet --check "$here/browser.sha256" && rpmkeys --checksig ./*.rpm >/dev/null)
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
    for f in "$here"/Ai*.qml; do
        if [[ -f "$f" ]]; then cp -- "$f" "$ui/"; fi
    done
)
sed -i '/function isTabEnabled(tabId) {/a\        if (tabId === "ai") return true;' "$ui/main.qml"
for item in IslandPopup IslandMorphWindow; do
    scope=popupRoot
    if [[ $item == IslandMorphWindow ]]; then scope=morphWin; fi
    file="$ui/$item.qml"
    sed -i '/return tabs;/i\        tabs.push({id:"ai",label:"AI",icon:"tools-wizard-symbolic"});' "$file"
    sed -i '/text: tabBtn.modelData.label/a\                                        visible: tabBtn.isSelected || tabBtn.modelData.id === "ai"' "$file"
    sed -i "/DropShelfModule {/i\\                    Loader { id: aiTrialLoader; objectName: \"aiTrialLoader\"; Layout.fillWidth: true; active: $scope.resolvedTab === \"ai\"; visible: active; source: \"TrialChat.qml\" }" "$file"
    sed -i 's/readonly property bool fileDialogOpen: shelfModule\.fileDialogOpen/readonly property bool fileDialogOpen: shelfModule.fileDialogOpen || (aiTrialLoader.item !== null \&\& aiTrialLoader.item.fileDialogOpen === true)/' "$file"
    grep -Fq 'readonly property bool fileDialogOpen: shelfModule.fileDialogOpen || (aiTrialLoader.item !== null && aiTrialLoader.item.fileDialogOpen === true)' "$file" || { echo "failed to patch fileDialogOpen in $file" >&2; exit 1; }
    grep -q 'objectName: "aiTrialLoader"' "$file"
    grep -q TrialChat "$file"
done
# An overlay would cover the file dialog. Step behind it until the Island gets the
# keyboard back. "active" stays true while a dialog of this window has it.
sed -i 's/^    LayerShell\.Window\.layer: LayerShell\.Window\.LayerOverlay$/    LayerShell.Window.layer: morphWin.fileDialogOpen \&\& morphWin.activeFocusItem === null ? LayerShell.Window.LayerBottom : LayerShell.Window.LayerOverlay/' "$ui/IslandMorphWindow.qml"
grep -q 'activeFocusItem === null ? LayerShell.Window.LayerBottom' "$ui/IslandMorphWindow.qml"
display=gtk,gl=off
limit=3000
extra_cmdline=""
if [[ $3 == check ]]; then
    display=none
    limit=135
    touch overlay/fixture/smoke
    sed -i '/property string activeTab:/a\    Timer { interval: 8500; running: true; onTriggered: root.openTab("ai") }' "$ui/main.qml"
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
fi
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
go -C "$here/../.." build -trimpath -buildvcs=false -o "$work/overlay/fixture/probe" .
chmod -R a+rX overlay
isoinfo -R -i "$iso" -x /boot/x86_64/loader/linux > kernel
isoinfo -R -i "$iso" -x /boot/x86_64/loader/initrd > initrd
truncate -s %4 initrd
(cd overlay && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) >> initrd
export TMPDIR="$work"
nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
    -name "Island AI - Fedora 43 KDE - $3" -machine q35,accel=kvm -cpu host -smp 2 -m 5632 \
    -netdev user,id=nat,ipv6=off -device virtio-net-pci,netdev=nat \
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
    if ! kill -0 "$vm" 2>/dev/null; then
        wait "$vm"
        vm=
        [[ $3 == manual || $3 == media ]] && exit 0
        break
    fi
done
[[ $3 == manual || $3 == media ]] || exit 1
