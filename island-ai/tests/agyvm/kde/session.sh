#!/usr/bin/bash
set -eu
umask 077
[[ $0 == /run/island/session.sh && $(systemd-detect-virt --vm) == kvm && $EUID == 1000 ]]
grep -qw island.acp=isolated /proc/cmdline
echo 'ISLAND_ACP kde=konsole' >/dev/ttyS0
plasmashell --version | awk '$2 ~ /^[0-9.]+$/ {print "ISLAND_ACP plasma=" $2}' >/dev/ttyS0
for port in /run/island/lane{1..60}; do
    if [[ ! -r $port || ! -w $port ]]; then
        echo 'ISLAND_ACP kde=no-ports' >/dev/ttyS0
        echo 'VM ports unavailable. Do not sign in.'
        sleep 15
        exit 1
    fi
done
echo 'Checking isolated login state and TLS without credentials...'
if systemd-run --user --quiet --scope -p CPUQuota=50% -p MemoryHigh=640M -p MemoryMax=1G -p TasksMax=256 /run/island/probe preflight > >(tee /dev/ttyS0); then
    echo 'Ready for sign-in.'
else
    echo "ISLAND_ACP preflight_exit=$?" >/dev/ttyS0
    echo 'Blocked. No account access. Close this VM.'
    sleep 90
    exit 1
fi
action=$(cat /run/island/action)
echo "Island AI | Fedora KDE Live | Google TEST account only | $action"
echo 'Check that extra AI credits are disabled or unavailable. Google may retain interactions.'
echo 'Use Firefox inside this VM. Copy the Google URL with Ctrl+Shift+C, paste into Firefox.'
echo 'Enter the authorization code ONLY at the official CLI prompt with Ctrl+Shift+V.'
echo '1 + Enter to confirm overages OFF and start. 0 + Enter to cancel.'
while IFS= read -r answer; do
    case $answer in
        1) break ;;
        0) exit 0 ;;
        *) echo 'Type 1 or 0 and press Enter.' ;;
    esac
done
[[ ${answer:-} == 1 ]]
mkdir -m700 "$XDG_RUNTIME_DIR/island-browser"
cp /run/island/user.js "$XDG_RUNTIME_DIR/island-browser/"
# This private profile is separate from the guest's default Firefox.
# Start it only after the worker has bound its proxy.
(
    for _ in {1..100}; do
        if [[ -S /tmp/egress/proxy ]]; then
            sleep 1
            echo 'ISLAND_ACP kde=firefox-start' >/dev/ttyS0
            exec /usr/bin/firefox --no-remote --profile "$XDG_RUNTIME_DIR/island-browser" https://accounts.google.com/
        fi
        sleep .1
    done
    echo 'ISLAND_ACP kde=proxy-missing' >/dev/ttyS0
) </dev/null >/dev/null 2>&1 &
original=$(stty -g)
trap 'stty "$original"' EXIT
set +e
systemd-run --user --quiet --scope -p CPUQuota=50% -p MemoryHigh=640M -p MemoryMax=1G -p TasksMax=256 \
    /run/island/probe "$action" 0<>/dev/tty > >(tee /dev/ttyS0)
result=$?
stty "$original"
echo "ISLAND_ACP kde_exit=$result" >/dev/ttyS0
echo "Probe finished ($result). Close the VM window to discard the Live session."
sleep 120
