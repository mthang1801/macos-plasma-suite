#!/usr/bin/env bash
# The trial's way of opening KWallet, against the real ksecretd, in bwrap with a
# HOME, /run, network and session bus of its own; that bus can start nothing.
# wallet_test.sh TRIAL AGY
set -uo pipefail
if [[ ${ISLAND_WALLET_TEST:-} != inside ]]; then
    trial=$(realpath -e "$1") agy=$(realpath -e "$2")
    stage=$(mktemp -d "${TMPDIR:-/var/tmp}/island-wallet.XXXXXXXX")
    trap 'rm -r -- "$stage"' EXIT
    cp -- "$trial" "$stage/trial"
    cp -- "$agy" "$stage/agy"
    cp -- "$0" "$stage/test.sh"
    timeout 120 bwrap --unshare-all --die-with-parent --ro-bind / / --dev /dev --proc /proc \
        --tmpfs /home --tmpfs /run --tmpfs /tmp --ro-bind "$stage" "$stage" --clearenv \
        --setenv HOME /home/w --setenv USER w --setenv PATH /usr/bin --setenv ISLAND_WALLET_TEST inside \
        --setenv ISLAND_TRIAL_SANDBOX 1 --setenv XDG_RUNTIME_DIR /run/w --setenv QT_QPA_PLATFORM offscreen --dir /home/w --dir /run/w \
        /usr/bin/bash "$stage/test.sh" "$stage"
    exit
fi
stage=$1
[[ $HOME == /home/w && ! -e /run/user/$(id -u)/bus ]] || exit 1 # the sandbox only
chmod 700 "$XDG_RUNTIME_DIR"
cat >"$HOME/bus.conf" <<CONF
<busconfig><type>session</type><listen>unix:path=$XDG_RUNTIME_DIR/bus</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
CONF
export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
dbus-daemon --config-file="$HOME/bus.conf" --fork || exit 1
mkdir -p "$HOME/.config"
printf '[Wallet]\nFirst Use=false\n' >"$HOME/.config/kwalletrc"

failed=0
expect() { # what, wanted, command...
    local got
    got=$("${@:3}" 2>&1)
    [[ $got == "$2" ]] || { echo "wallet_test: $1: wanted '$2', got '$got'"; failed=1; }
}
t=$stage/trial
# In the guest one runs already, started by the portal, with no wallet yet.
/usr/bin/ksecretd >"$HOME/first-ksecretd.log" 2>&1 &
sleep 2
expect "first opening" unlocked "$t" secret init
expect "status" unlocked "$t" secret status
expect "store the sign-in" "" "$t" secret store
expect "signed in" "signed in" "$stage/agy" login --status
expect "lock" locked "$t" secret lock
expect "status when locked" locked "$t" secret status
expect "unlock" unlocked "$t" secret unlock
expect "signed in after unlock" "signed in" "$stage/agy" login --status
# The owner's case of "the store is not yet started".
expect "stop" "" "$t" secret stop
expect "stopped" absent "$t" secret status
expect "unlock from stopped" unlocked "$t" secret unlock
expect "signed in after a stop" "signed in" "$stage/agy" login --status
"$t" secret stop
((failed)) && { sed 's/^/  ksecretd: /' "$HOME"/ksecretd.log 2>/dev/null | tail -n 20; exit 1; }
echo "wallet_test: ok"
