#!/usr/bin/env bash
# Boot the signed Fedora KDE Live image with a test-only initramfs overlay.
set -euo pipefail
umask 077
export LC_ALL=C
case ${1-} in
    low|low-swap) mib=2048 ;;
    reduced)  mib=3072 ;;
    standard) mib=4096 ;;
    normal)   mib=8192 ;;
    *) echo "Usage: $0 low|low-swap|reduced|standard|normal Fedora-KDE-Live.iso [quick|full]" >&2; exit 2 ;;
esac
[[ $# -ge 2 && $# -le 3 && -f $2 ]] || exit 2
case ${3-quick} in
    quick) warm=15; idle=12; duration=30 ;;
    full) warm=120; idle=600; duration=600 ;;
    *) exit 2 ;;
esac
renderer=${ISLAND_VM_RENDERER-default}
[[ $renderer == default || $renderer == software ]] || exit 2
first=${ISLAND_FIRST_TAB-media}
variant=${ISLAND_VARIANT-original}
case $first in media|privacy|timer|shelf|live) ;; *) exit 2 ;; esac
case $variant in original|lazy|shell|noshadow|solid|deferred|reserved) ;; *) exit 2 ;; esac
protocol=stages1
if [[ ${ISLAND_RENDER:-0} == 1 ]]; then
    [[ $variant == original ]] || exit 2
    protocol=render1
fi
iso=$(realpath -e -- "$2")
[[ $iso != *,* ]] || exit 2
# Pinned from the signed Fedora-KDE-{43-1.6,45-1.4}-x86_64-CHECKSUM manifests.
case $(sha256sum < "$iso") in
    181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab*) release=43 ;;
    79703d9f3b21a4f7873f2874ec129d6511cb00a08532d8f9b36daacaa96e97a5*) release=45 ;;
    *) echo 'Fedora KDE SHA-256 mismatch' >&2; exit 1 ;;
esac
disk=
if [[ $release == 43 && $protocol == render1 ]]; then
    [[ -n ${ISLAND_F43_DISK:-} && $1 != low-swap ]] || {
        echo 'Prepare a disposable Fedora 43 disk using render/prepare43.sh' >&2
        exit 2
    }
    disk=$(realpath -e -- "$ISLAND_F43_DISK")
    [[ -f $disk && $disk != *,* && $(stat -c%s "$disk") == 23622320128 ]]
    [[ $(blkid -p -s LABEL -o value "$disk") == ISLAND43 ]]
fi
here=$(cd -- "$(dirname -- "$0")" && pwd)
repo=$(git -C "$here" rev-parse --show-toplevel)
rev=$(git -C "$repo" rev-parse HEAD)
work=$(mktemp -d /var/tmp/island-kde.XXXXXXXX)
vm=
# shellcheck disable=SC2329 # EXIT trap
cleanup() {
    if [[ -n $vm ]]; then
        kill -TERM "$vm" 2>/dev/null || :
        wait "$vm" 2>/dev/null || :
    fi
    rm -r -- "$work"
}
trap cleanup EXIT
cd "$work"
cp "$here/report.awk" .
mkdir -p overlay/var/lib/dracut/hooks/pre-pivot overlay/fixture
git -C "$repo" archive "$rev" plasmoids/island shared | tar -xf - -C overlay/fixture
mv overlay/fixture/shared overlay/fixture/plasmoids/island/contents/ui/
entry=overlay/fixture/plasmoids/island/contents/ui/main.qml
window=${entry%/*}/IslandMorphWindow.qml
content=content
if [[ $variant =~ ^(lazy|shell|deferred|reserved)$ ]]; then
    git -C "${entry%/*}" apply "$here/lazy.patch"
    view='({media:mediaLoader, live:liveLoader, privacy:privacyLoader, timer:timerLoader, shelf:shelfLoader})[tab].item'
    if [[ $variant == shell ]]; then
        sed -i 's/^                        active: morphWin.visible .*/                        active: false/' "$window"
        [[ $(grep -c '^                        active: false$' "$window") == 5 ]]
        view=contentWrapper
        content='"-"'
    elif [[ $variant == deferred || $variant == reserved ]]; then
        sed -i -e '/^    id: morphWin$/r '"$here/after-swap.qml.inc" \
            -e 's/active: morphWin.visible \&\&/active: morphWin.visible \&\& morphWin.probePainted \&\&/' "$window"
        [[ $(grep -c 'active: .*morphWin.probePainted' "$window") == 5 ]]
        if [[ $variant == reserved ]]; then
            # Use the existing window floor less its two shadow pads.
            sed -i 's/targetExpandedHeight: Math.max(156,/targetExpandedHeight: Math.max(400 - 2 * shadowPad,/' "$window"
            grep -q 'targetExpandedHeight: Math.max(400 - 2 [*] shadowPad,' "$window"
        fi
    fi
else
    sed -i -e '/^                    NowPlayingModule {$/a\                        id: probeMedia' \
           -e '/^                    LiveActivityModule {$/a\                        id: probeLive' \
           -e '/^                    PrivacyModule {$/a\                        id: probePrivacy' \
           -e '/^                    TimerModule {$/a\                        id: probeTimer' "$window"
    view='({media:probeMedia, live:probeLive, privacy:probePrivacy, timer:probeTimer, shelf:shelfModule})[tab]'
fi
case $variant in
    noshadow)
        sed -i '/^            \/\/ Soft ambient drop shadow/{n;a\                visible: false // probeShadow
        }' "$window"
        grep -q probeShadow "$window" ;;
    solid)
        # Only the outer body gradient. Keep the inner gloss, border and shadow.
        sed -i '/^            gradient: Gradient {$/,/^            }$/c\            color: "#ED090B12" // probeSolid' "$window"
        [[ $(grep -c probeSolid "$window") == 1 ]] ;;
esac
sed "s/@VIEW@/$view/" "$here/timing.qml.inc" > timing
sed -i '/^    id: morphWin$/r timing' "$window"
sed -e "s/@WARM@/$warm/g" -e "s/@IDLE@/$idle/g" -e "s/@DURATION@/$duration/g" \
    -e "s/@FIRST@/$first/g" -e "s/@CONTENT@/$content/g" "$here/driver.qml.inc" > driver
sed -i '/^    id: root$/r driver' "$entry"
grep -q 'ISLAND_END' "$entry"
if [[ $protocol == render1 ]]; then
    "$here/render/build.sh" overlay/fixture
    sed -i -e '1i import Island.Probe 1.0' \
        -e '/^    id: root$/a\    RenderProbe { id: renderProbe }' \
        -e '/^            start = previous = Date.now()/i\            renderProbe.begin(morphOverlay)' \
        -e '/function onFrameSwapped() {/a\            if (start \&\& delays.length === 0) renderProbe.delivered()' \
        -e '/console.warn("ISLAND_TIMING"/a\            console.warn("ISLAND_RENDER", tab, renderProbe.finish())' "$entry"
fi
cp "$here/session.sh" overlay/fixture/
# On the smallest image, avoid queuing panel creation during Plasma startup.
bootwait=5
if [[ $1 == low ]]; then bootwait=120; fi
echo "$bootwait" > overlay/fixture/bootwait
scratch=()
startup=200
if [[ $1 == low-swap ]]; then
    # This private, empty file is a disposable virtio disk. Only the guest
    # activates it. Never pass a host device or existing disk to mkswap.
    fallocate -l 1G guest-swap.raw
    mkswap --label ISLAND-TEST guest-swap.raw >/dev/null
    scratch=(-drive "file=guest-swap.raw,if=virtio,format=raw")
    touch overlay/fixture/swap
    startup=360
fi
if [[ $renderer == software ]]; then
    touch overlay/fixture/software
fi
cp "$here/pre-pivot.sh" overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
if [[ ${3-quick} == full ]]; then
    # Only in the disposable guest, for the duration of the long sample.
    sed -i 's|^ExecStart=|ExecStart=/usr/bin/kde-inhibit --power --screenSaver |' \
        overlay/var/lib/dracut/hooks/pre-pivot/95-island.sh
fi
chmod -R a+rX overlay
isoinfo -R -i "$iso" -x /boot/x86_64/loader/linux > kernel
isoinfo -R -i "$iso" -x /boot/x86_64/loader/initrd > initrd
# The kernel expects an uncompressed newc archive on a four-byte boundary.
truncate -s %4 initrd
(cd overlay && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) >> initrd
echo "ISLAND_VM $1 $mib $rev Fedora-$release ${3-quick} $renderer" | tee metrics
echo "ISLAND_TRIAL $first $variant $protocol" | tee -a metrics
ulimit -c 0
if [[ $1 == low-swap || -n $disk ]]; then ulimit -f 1048576; else ulimit -f 65536; fi
args="root=live:CDLABEL=Fedora-KDE-Live-$release rd.live.image island.test=1"
rootdrive="file=$iso,format=raw,media=cdrom,readonly=on"
if [[ -n $disk ]]; then
    export TMPDIR="$work"
    rootdrive="file=$disk,format=raw,if=virtio,snapshot=on"
    args='root=LABEL=ISLAND43 rw island.test=1'
fi
args+=' console=tty0 console=ttyS0,115200 systemd.journald.forward_to_console=1 systemd.journald.max_level_console=warning'
nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
    -machine q35,accel=kvm -cpu host -smp 2 -m "$mib" -nic none \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -device virtio-vga -display none -monitor none -serial file:console.log \
    -drive "$rootdrive" \
    "${scratch[@]}" \
    -kernel kernel -initrd initrd -append "$args" </dev/null &
vm=$!
for ((i=0; i<bootwait+warm+idle+duration+startup; ++i)); do
    sleep 1
    kill -0 "$vm" 2>/dev/null || break
    if grep -aqE 'ISLAND_FAIL|kwin_wayland: symbol lookup error|error when loading applet "com.macosglass.island"' console.log; then
        break
    fi
    if grep -aq 'ISLAND_END' console.log; then
        grep -aoE 'ISLAND_[A-Z]+[ a-zA-Z0-9.-]*' console.log >> metrics
        tail -n +3 metrics
        gawk -f report.awk metrics
        exit 0
    fi
done
if [[ -f console.log ]]; then
    grep -aoE 'ISLAND_(STAGE|STACK|PID|STATE|MEMORY|PRESSURE|SWAP|FAIL)[ a-zA-Z0-9.-]*|error when loading applet "com.macosglass.island"|[a-zA-Z0-9-]+\.service: start operation timed out' console.log |
        tail -20 >&2 || :
fi
echo "Guest did not complete the probe" >&2
exit 1
