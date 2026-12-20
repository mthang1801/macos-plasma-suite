#!/usr/bin/env bash
# Disposable GUI control. Only the pinned Live CD is attached to the guest.
set -euo pipefail
umask 077
ulimit -c 0
export LC_ALL=C GOWORK=off GOPROXY=off GONOPROXY=none CGO_ENABLED=0 GOMAXPROCS=2
[[ $EUID != 0 && -w /dev/kvm && $# == 2 && ($2 == login || $2 == prompt) ]]
awk '/^MemAvailable:/ {ok=$2>=8388608} END {exit !ok}' /proc/meminfo
iso=$(realpath -e "$1")
[[ -f $iso && $iso != *,* ]]
case $(sha256sum <"$iso") in
    181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab*) release=43 ;;
    79703d9f3b21a4f7873f2874ec129d6511cb00a08532d8f9b36daacaa96e97a5*) release=45 ;;
    *) exit 2 ;;
esac
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d /var/tmp/island-live.XXXXXXXX)
vm=
bridge=
# shellcheck disable=SC2329
cleanup() {
    for child in "$vm" "$bridge"; do
        if [[ -n $child ]]; then
            kill -TERM "$child" 2>/dev/null || :
            wait "$child" 2>/dev/null || :
        fi
    done
    # Retain only stage markers. Never export the terminal or browser data.
    if [[ -f "$work/status" ]]; then
        tr -d '\r' < "$work/status" | grep -aEx 'ISLAND_ACP (probe=(connected|certificate|timeout|interrupted)|kde=(hook|devices|ports|no-ports|firefox-start|proxy-missing|konsole|ready|signed-out|cli-tls|browser-tls|firefox-connect)|plasma=[0-9.]+|(devices|ports|worker_exit|preflight_exit|kde_exit)=[0-9]{1,3}|phase=(login|login-exited private=verified|select-model|prompt-budget-reserved)|auth=session-open|prompts=0|model=gemini prompts=1 response=verified|logout=discarded fresh=locked|session_failure=(transport|sign-in|access|quota|model|protocol|timeout)|PASS)' || :
    fi
    rm -r -- "$work"
}
trap cleanup EXIT
cd "$work"
mkdir -p overlay/var/lib/dracut/hooks/pre-pivot overlay/fixture
cp "$here/pre-pivot.sh" overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
cp "$here"/{ports.sh,session.sh,user.js} overlay/fixture/
cp -L "$(type -P agy)" overlay/fixture/agy
[[ $(sha256sum <overlay/fixture/agy) == 93a2c733b736b700109b4efe9455e553fd97727d69f3dd3974cda0229b899a57* ]]
cp -L /etc/pki/tls/certs/ca-bundle.crt overlay/fixture/ca.pem
echo "$2" >overlay/fixture/action
go -C "$here/.." build -trimpath -buildvcs=false -o "$work/overlay/fixture/probe" .
go -C "$here/../../authbridge" build -trimpath -buildvcs=false -o "$work/bridge" .
chmod -R a+rX overlay
isoinfo -R -i "$iso" -x /boot/x86_64/loader/linux > kernel
isoinfo -R -i "$iso" -x /boot/x86_64/loader/initrd > initrd
truncate -s %4 initrd
(cd overlay && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) >> initrd
serial=()
for n in {1..60}; do
    bus=$(( (n-1) / 12 ))
    port=$(( (n-1) % 12 + 1 ))
    if (( port == 1 )); then serial+=(-device "virtio-serial-pci,id=transport$bus"); fi
    serial+=(-chardev "socket,id=c$n,path=lane$n,server=on,wait=on"
        -device "virtserialport,bus=transport$bus.0,nr=$port,chardev=c$n,name=lane$n")
done
echo "ISLAND_ACP kde_release=$release mode=$2"
nice -n 10 qemu-system-x86_64 -name "Island AI - Fedora KDE $release" \
    -no-user-config -nodefaults -no-reboot -machine q35,accel=kvm -cpu host -smp 2 -m 5120 -nic none \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -device virtio-vga -device qemu-xhci -device usb-tablet -display gtk,gl=off -monitor none \
    -serial file:status "${serial[@]}" -drive "file=$iso,format=raw,media=cdrom,readonly=on" \
    -kernel kernel -initrd initrd -append "root=live:CDLABEL=Fedora-KDE-Live-$release rd.live.image island.acp=isolated console=tty0 quiet" \
    </dev/null >/dev/null 2>qemu.log &
vm=$!
./bridge "$vm" kde &
bridge=$!
if ! timeout 900 tail --pid="$vm" -f /dev/null; then exit 1; fi
wait "$vm" || { tail -2 qemu.log >&2; exit 1; }
vm=
wait "$bridge" || { echo 'ISLAND_ACP bridge=closed'; exit 1; }
bridge=
