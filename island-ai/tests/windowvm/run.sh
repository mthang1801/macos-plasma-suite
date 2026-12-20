#!/usr/bin/env bash
# Host launcher. Use the P0.2D test disk with disposable writes only.
set -euo pipefail
umask 077
export LC_ALL=C GOWORK=off GOPROXY=off GONOPROXY=none CGO_ENABLED=0 GOMAXPROCS=2
prefix=WINDOW
order=
limit=150
verify=verify.awk
case ${1:-} in
    --chat-soak|--chat-pilot)
        prefix=CHAT; order=${1#--chat-}; verify=soak.awk
        if [[ $order == soak ]]; then limit=4400; fi
        shift ;;
    --chat) prefix=CHAT; shift ;;
    --chat-ab|--chat-ba) prefix=CHAT; order=${1#--chat-}; shift ;;
esac
[[ $EUID != 0 && $# == 2 && -w /dev/kvm ]]
awk '/^MemAvailable:/ {ok=$2>=10485760} END {exit !ok}' /proc/meminfo
iso=$(realpath -e -- "$1")
disk=$(realpath -e -- "$2")
[[ -f $iso && -f $disk && $disk != *,* && $(stat -c%s "$disk") == 23622320128 ]]
[[ $(blkid -p -s LABEL -o value "$disk") == ISLAND43 ]]
[[ $(sha256sum < "$iso") == 181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab* ]]
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(mktemp -d /var/tmp/island-review.XXXXXXXX)
vm=
# shellcheck disable=SC2329
cleanup() {
    if [[ -n $vm ]]; then
        kill -TERM "$vm" 2>/dev/null || :
        wait "$vm" 2>/dev/null || :
    fi
    rm -r -- "$work"
}
trap cleanup EXIT
cd "$work"
mkdir -p overlay/var/lib/dracut/hooks/pre-pivot overlay/fixture
cp "$here/../baseline/pre-pivot.sh" overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
cp -r "$here"/{applet,private.conf} overlay/fixture/
if [[ $prefix == CHAT ]]; then
    here="$here/../chatvm"
    cp "$here/main.qml" overlay/fixture/applet/contents/ui/
    if [[ -n $order ]]; then printf '%s\n' "$order" >overlay/fixture/order; fi
    if [[ $verify == soak.awk ]]; then
        cp "$here/Soak.qml" overlay/fixture/applet/contents/ui/
        cp "$here/soak.sh" overlay/fixture/
    fi
    "$here/build.sh" "$work/overlay/fixture"
else
    cp "$here"/{observe.js,explorer.qml} overlay/fixture/
fi
cp "$here"/{install.sh,session.sh} overlay/fixture/
# shellcheck disable=SC2016 # Expand $units only in the guest hook.
sed -i '/^    if \[ -e \/fixture\/software/i\    echo "ExecStartPre=/usr/bin/bash /run/island/install.sh" >> "$units/plasma-plasmashell.service.d/island.conf"' overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
grep -q 'ExecStartPre=' overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
go -C "$here" build -trimpath -buildvcs=false -o "$work/overlay/fixture/windowprobe" .
chmod -R a+rX overlay
isoinfo -R -i "$iso" -x /boot/x86_64/loader/linux > kernel
isoinfo -R -i "$iso" -x /boot/x86_64/loader/initrd > initrd
truncate -s %4 initrd
(cd overlay && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) >> initrd
export TMPDIR="$work"
ulimit -c 0
ulimit -f 1048576
nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
    -machine q35,accel=kvm -cpu host -smp 2 -m 8192 -nic none \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -device virtio-vga -display none -monitor none -serial file:console.log \
    -drive "file=$disk,format=raw,if=virtio,snapshot=on" -kernel kernel -initrd initrd \
    -append 'root=LABEL=ISLAND43 rw island.window=1 console=tty0 console=ttyS0,115200 systemd.journald.forward_to_console=1 systemd.journald.max_level_console=warning' </dev/null &
vm=$!
lastBlock=0
for ((i=0;i<limit;i++)); do
    if [[ $verify == soak.awk ]] && ! awk '/^MemAvailable:/ {ok=$2>=2097152} END {exit !ok}' /proc/meminfo; then
        echo "Host memory reserve low, stopping the disposable VM" >&2
        exit 1
    fi
    if [[ $order == soak && -s console.log ]]; then
        # A blocked Wayland presentation must not hold the guest for an hour.
        marker=$(grep -acE 'CHAT_STAGE soak|CHAT_BLOCK ' console.log || :)
        if (( marker > 1 )); then
            if [[ $marker != "${previous:-}" ]]; then previous=$marker; lastBlock=$i; fi
            if (( i - lastBlock > 90 )); then
                echo "No streaming progress for 90s" >&2
                break
            fi
        fi
    fi
    sleep 1
    kill -0 "$vm" 2>/dev/null || break
    if grep -aqE "${prefix}_(FAIL|END|BLOCKED)" console.log; then break; fi
done
{
    if [[ $prefix == WINDOW ]] && grep -aq 'Missing.Island.Test' console.log; then echo "WINDOW_IMPORT missing"; fi
    grep -aoE "${prefix}_[A-Z_]+[ a-zA-Z0-9_.=/-]*" console.log || :
} >trace
cat trace
awk -v order="$order" -f "$here/$verify" trace >&2
