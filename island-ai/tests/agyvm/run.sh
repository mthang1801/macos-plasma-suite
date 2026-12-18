#!/usr/bin/env bash
# Build an ephemeral initramfs. Never execute the CLI outside KVM.
set -euo pipefail
umask 077
export LC_ALL=C
[[ $# == 0 || ( $# == 1 && ( $1 == --egress || $1 == --mcp ) ) ]] || exit 2
[[ $EUID != 0 && $(uname -m) == x86_64 ]] || exit 2
cd -- "$(dirname -- "$0")/../.."
kernel=/boot/vmlinuz-$(uname -r)
[[ -r $kernel && -w /dev/kvm ]]
awk '/^MemAvailable:/ {ok=$2>=6291456} END {exit !ok}' /proc/meminfo
work=$(mktemp -d /var/tmp/island-acp.XXXXXXXX)
trap 'rm -r -- "$work"' EXIT
mkdir -p "$work/root"/{bin,lib64,etc,proc,dev,tmp}
export GOWORK=off GOPROXY=off GONOPROXY=none CGO_ENABLED=0 GOMAXPROCS=2
go build -trimpath -buildvcs=false -o "$work/root/init" ./tests/agyvm
if [[ $# == 0 ]]; then
    cli=$(type -P agy)
    [[ -f $cli && -x $cli ]]
    cp -L -- "$cli" "$work/root/bin/agy"
    echo "ISLAND_ACP kernel=$(uname -r) sha256=$(sha256sum < "$work/root/bin/agy" | cut -d' ' -f1)"
else
    touch "$work/root/${1#--}"
    echo "ISLAND_ACP kernel=$(uname -r) synthetic-only"
fi
cp -L /usr/bin/bwrap "$work/root/bin/"
cp -L /lib64/{ld-linux-x86-64.so.2,libc.so.6,libdl.so.2,libm.so.6,libpthread.so.0,librt.so.1,libresolv.so.2,libselinux.so.1,libcap.so.2,libgcc_s.so.1,libpcre2-8.so.0} "$work/root/lib64/"
cd "$work"
chmod 755 root root/{bin,lib64,etc} root/bin/* root/lib64/* root/init
chmod 1777 root/tmp
echo 'probe:x:1000:1000:Probe:/home/probe:/bin/false' > root/etc/passwd
chmod 644 root/etc/passwd
(cd root && find . -print0 | cpio --null --quiet -o -H newc --owner=0:0) > initrd
ulimit -c 0
ulimit -f 4096
timeout -k 3 60 nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
    -machine q35,accel=kvm -cpu host -smp 2 -m 3072 -nic none \
    -sandbox on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny \
    -display none -monitor none -serial file:console.log -kernel "$kernel" -initrd initrd \
    -append 'console=ttyS0,115200 quiet panic=1 island.acp=offline' </dev/null
tr -d '\r' < console.log | grep -a '^ISLAND_ACP ' > result || :
cat result
[[ $(grep -cx 'ISLAND_ACP PASS' result) == 1 && $(tail -1 result) == 'ISLAND_ACP PASS' ]]
case ${1-} in
    --mcp) [[ $(grep -c '^ISLAND_ACP mcp=.* verified$' result) == 10 ]] ;;
    --egress) grep -q '^ISLAND_ACP resolutions=.*proxy_absent=blocked$' result ;;
    '') grep -qx 'ISLAND_ACP session=new sign-in-required' result ;;
esac
