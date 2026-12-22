#!/usr/bin/env bash
# Build an ephemeral initramfs. Never execute the CLI outside KVM.
set -euo pipefail
umask 077
export LC_ALL=C
(( $# <= 1 )) || exit 2
ram=3072
limit=60
benchmark=false
link=
serial=()
input=/dev/null
output=/dev/null
case ${1-} in
    --recovery) ram=4096 ;;
    --recovery-low) ram=2048 ;;
    --cold|--load|--hold) ram=4096; limit=95; benchmark=true ;;
    --cold-low|--load-low|--hold-low) ram=2048; limit=95; benchmark=true ;;
    --pressure-ram) ram=1536; benchmark=true ;;
    --pressure-parent) ram=2048; benchmark=true ;;
    --auth-link|--auth-fault) link=fixture; serial=(-serial null) ;;
    --auth-tls) link=tls ;;
    --auth-login|--auth-prompt)
        [[ -t 0 && -t 2 && ${ISLAND_INTERACTIVE:-} == personal-test ]] || exit 2
        link=${1#--auth-}
        scope='Login and fresh ACP session only. No prompt.'
        if [[ $link == prompt ]]; then scope='After login, choose 1 for one synthetic prompt or 0 for none.'; fi
        printf '%s\n' 'Island AI | VM KVM | Google personal TEST account only' \
            "$scope" \
            'Google may retain interactions. No local files, tools, screenshots or real data.' \
            'Check that Settings > Models > Enable AI credit overages is OFF for the test account.' \
            '1 + Enter = I confirm extra credits are disabled or unavailable on my TEST account.' \
            '0 + Enter = Cancel. Do not enter a password or code here.' >/dev/tty
        # Read complete lines so editing keys do not submit partial input.
        deadline=$((SECONDS + 300))
        while true; do
            remaining=$((deadline - SECONDS))
            (( remaining > 0 )) || exit 124
            printf 'Confirm [1/0] > ' >/dev/tty
            IFS= read -r -t "$remaining" confirmation </dev/tty || exit 124
            case $confirmation in
                1) break ;;
                0) exit 2 ;;
                *) printf '%s\n' 'Invalid choice. Type 1 or 0 and press Enter.' >/dev/tty ;;
            esac
        done
        unset confirmation
        printf '%s\n' 'Starting isolated VM. Wait for the official agy login prompt...' >/dev/tty
        limit=600
        input=/dev/tty
        output=/dev/tty
        serial=(-chardev "stdio,id=login,signal=off" -serial chardev:login)
        ;;
    --tools|--auth|--egress|--mcp|'') ;;
    *) exit 2 ;;
esac
[[ $EUID != 0 && $(uname -m) == x86_64 ]] || exit 2
cd -- "$(dirname -- "$0")/../.."
kernel=/boot/vmlinuz-$(uname -r)
[[ -r $kernel && -w /dev/kvm ]]
awk '/^MemAvailable:/ {ok=$2>=6291456} END {exit !ok}' /proc/meminfo
work=$(mktemp -d /var/tmp/island-acp.XXXXXXXX)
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
    rm -r -- "$work"
}
trap cleanup EXIT
mkdir -p "$work/root"/{bin,lib64,etc,proc,dev,tmp}
export GOWORK=off GOPROXY=off GONOPROXY=none CGO_ENABLED=0 GOMAXPROCS=2
go build -trimpath -buildvcs=false -o "$work/root/init" ./tests/agyvm
if [[ -n $link ]]; then
    go build -trimpath -buildvcs=false -o "$work/bridge" ./tests/authbridge
    printf '%s' "$link" > "$work/root/link-mode"
    chmod 644 "$work/root/link-mode"
    if [[ $link != fixture ]]; then
        cp -L /etc/pki/tls/certs/ca-bundle.crt "$work/root/ca.pem"
        chmod 644 "$work/root/ca.pem"
    fi
    serial+=(-device "virtio-serial-pci,id=transport")
    for n in {1..12}; do
        serial+=(-chardev "socket,id=c$n,path=lane$n,server=on,wait=on"
            -device "virtserialport,bus=transport.0,nr=$n,chardev=c$n,name=lane$n")
    done
fi
if $benchmark; then
    touch "$work/root/load"
    if [[ $1 == --hold* ]]; then touch "$work/root/hold"; fi
    if [[ $1 == --pressure-parent ]]; then touch "$work/root/pressure-parent"; fi
    echo "ISLAND_ACP mode=$1 ram_mib=$ram"
fi
if [[ $# == 0 || $1 == --auth || $1 == --tools || $link == prompt || $link == login || $1 == --cold* || $1 == --hold* || $1 == --pressure-* ]]; then
    cli=$(type -P agy)
    [[ -f $cli && -x $cli ]]
    cp -L -- "$cli" "$work/root/bin/agy"
    if [[ ${1:-} == --auth || ${1:-} == --tools ]]; then touch "$work/root/${1#--}"; fi
    digest=$(sha256sum < "$work/root/bin/agy" | cut -d' ' -f1)
    echo "ISLAND_ACP kernel=$(uname -r) sha256=$digest"
    case $digest in
        46f8a7a8ecf450c1beab8af0efc0de1093f910f87eb057f650952a74ded674df) version=1.6.0 ;;
        93a2c733b736b700109b4efe9455e553fd97727d69f3dd3974cda0229b899a57) version=1.6.1 ;;
        d44ab3fb5911bb0d5cf11ec64b53c6bb5f53d2958b01431c99ab3c3750052fab) version=1.6.2 ;;
        *) echo 'Unreviewed CLI binary' >&2; exit 1 ;;
    esac
    # P0.5D cold-start traces compare only the original binary.
    if [[ ${1-} == --cold* ]]; then [[ $version == 1.6.0 ]]; fi
    if [[ ${1-} == --tools ]]; then [[ $version == 1.6.1 || $version == 1.6.2 ]]; fi
    if [[ ${1-} == --hold* || ${1-} == --pressure-* ]]; then [[ $version == 1.6.1 ]]; fi
    printf '%s' "$version" > "$work/root/cli-version"
else
    if [[ $1 == --recovery* ]]; then
        touch "$work/root/recovery"
        echo "ISLAND_ACP mode=$1 ram_mib=$ram"
    elif ! $benchmark && [[ -z $link ]]; then
        touch "$work/root/${1#--}"
    fi
    if [[ $link == tls ]]; then
        echo "ISLAND_ACP kernel=$(uname -r) tls-only"
    else
        echo "ISLAND_ACP kernel=$(uname -r) synthetic-only"
    fi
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
qemu=(nice -n 10 qemu-system-x86_64 -no-user-config -nodefaults -no-reboot \
    -machine "q35,accel=kvm" -cpu host -smp 2 -m "$ram" -nic none \
    -sandbox "on,obsolete=deny,elevateprivileges=deny,spawn=deny,resourcecontrol=deny" \
    -display none -monitor none -serial file:console.log "${serial[@]}" -kernel "$kernel" -initrd initrd \
    -append 'console=ttyS0,115200 quiet panic=1 island.acp=isolated')
if [[ -n $link ]]; then
    # Print fixed status markers even when QEMU or the host bridge fails.
    # Never relay the login terminal, QEMU diagnostics or free-form errors.
    link_status() {
        [[ -f console.log ]] || return 0
        tr -d '\r' < console.log | grep -aEx 'ISLAND_ACP (available_kib=[0-9]+ headroom_kib=[0-9]+ psi_full=[0-9]+[.][0-9]+|terminal=private echo=off|phase=(login|login-exited private=verified|select-model|prompt-budget-reserved)|session_failure=(transport|sign-in|access|quota|model|protocol|timeout)|auth=session-open|prompts=0|model=gemini prompts=1 response=verified|lanes=[0-9]{1,2}|logout=discarded fresh=locked|BLOCKED exit status [0-9]{1,3})' || :
    }
    bridge_mode=$link
    if [[ $1 == --auth-fault ]]; then bridge_mode=reject; fi
    "${qemu[@]}" <"$input" >"$output" 2>qemu.log &
    vm=$!
    ./bridge "$vm" "$bridge_mode" &
    bridge=$!
    if ! timeout "$limit" tail --pid="$vm" -f /dev/null; then
        link_status
        echo 'ISLAND_ACP vm=timeout'
        exit 1
    fi
    link_status
    wait "$vm" || { echo 'ISLAND_ACP vm=failed'; exit 1; }
    vm=
    wait "$bridge" || { echo 'ISLAND_ACP bridge=blocked'; exit 1; }
    bridge=
    [[ $1 != --auth-fault ]]
    tr -d '\r' < console.log | grep -a '^ISLAND_ACP ' > result || :
    [[ $(grep -cx 'ISLAND_ACP PASS' result) == 1 && $(tail -1 result) == 'ISLAND_ACP PASS' ]]
    grep -qx "ISLAND_ACP link=$link verified" result
    if [[ $link == prompt || $link == login ]]; then
        grep -qx 'ISLAND_ACP auth=session-open' result
        grep -qx 'ISLAND_ACP logout=discarded fresh=locked' result
        if grep -qx 'ISLAND_ACP prompts=0' result; then
            ! grep -qE 'prompt-budget-reserved|prompts=1' result || exit 1
        else
            [[ $link == prompt && $(grep -cx 'ISLAND_ACP phase=prompt-budget-reserved' result) == 1 ]]
            grep -qx 'ISLAND_ACP model=gemini prompts=1 response=verified' result
        fi
    fi
    echo "ISLAND_ACP link=$link verified"
    echo 'ISLAND_ACP PASS'
    exit 0
else
    timeout -k 3 "$limit" "${qemu[@]}" </dev/null
fi
tr -d '\r' < console.log | grep -a '^ISLAND_ACP ' > result || :
cat result
[[ $(grep -cx 'ISLAND_ACP PASS' result) == 1 && $(tail -1 result) == 'ISLAND_ACP PASS' ]]
case ${1-} in
    --recovery*) grep -qx "ISLAND_ACP hung=cancel-received" result
        [[ $(grep -c "^ISLAND_ACP fault=.* remaining=0 recovered=1$" result) == 5 ]] ;;
    --tools) grep -qx 'ISLAND_ACP cli=sign-in-required prompts=0 builtins=unverified' result ;;
    --auth) grep -qx 'ISLAND_ACP auth=cancelled restart=locked second=clean keyring=absent prompts=0' result ;;
    --hold*) grep -qx 'ISLAND_ACP hold=sign-in-required prompts=0' result ;;
    --cold*) grep -qx 'ISLAND_ACP cold=sign-in-required' result ;;
    --load*) grep -q '^ISLAND_ACP chunks=96000 ' result ;;
    --mcp) [[ $(grep -c '^ISLAND_ACP mcp=.* verified$' result) == 10 ]] ;;
    --egress) grep -q '^ISLAND_ACP resolutions=.*proxy_absent=blocked$' result ;;
    '') grep -qx 'ISLAND_ACP session=new sign-in-required' result ;;
esac
