#!/usr/bin/env bash
# Two driver widgets on one screen must not pass for one: they would take the
# commands from each other. Offscreen, in bwrap with a bus that can start
# nothing. ISLAND_QMLTESTRUNNER names a qmltestrunner binary (Qt 6).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(realpath "$here/../../../../..")

if [[ ${1:-} != inside ]]; then
    set -e
    runner=$(realpath -e "${ISLAND_QMLTESTRUNNER:?set it to a qmltestrunner binary}")
    stage=$(mktemp -d "${TMPDIR:-/var/tmp}/island-driver.XXXXXXXX")
    trap 'rm -r -- "$stage"' EXIT
    mkdir -p "$stage/driver"
    cp "$here"/driver/contents/ui/{Driver,Notifications}.qml "$stage/driver/"
    cp "$here/tst_Two.qml" "$here/driver_test.sh" "$stage/"
    cp -- "$runner" "$stage/runner"
    GOWORK=off GOPROXY=off CGO_ENABLED=0 go -C "$repo/island-ai" build -p 4 -o "$stage/trial" ./tests/agyvm/kde/installed/trial
    timeout 60 bwrap --unshare-all --die-with-parent --new-session --clearenv \
        --ro-bind / / --dev /dev --proc /proc --tmpfs /home --tmpfs /run --tmpfs /tmp --ro-bind "$stage" "$stage" \
        --setenv ISLAND_TRIAL_SANDBOX 1 --setenv HOME /home/drv --setenv PATH /usr/bin --setenv LANG C.UTF-8 --dir /home/drv \
        /usr/bin/bash "$stage/driver_test.sh" inside "$stage"
    exit
fi

stage=$2
export XDG_RUNTIME_DIR=/run/drv
mkdir -p "$XDG_RUNTIME_DIR" /run/bus
chmod 700 "$XDG_RUNTIME_DIR"
printf '<busconfig><type>session</type><listen>unix:path=/run/bus/s</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>\n' \
    >"$HOME/bus.conf"
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/bus/s
dbus-daemon --config-file="$HOME/bus.conf" --nofork >"$HOME/bus.log" 2>&1 &
sleep 0.5
"$stage/trial" serve &
QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_FORCE_STDERR_LOGGING=1 \
    "$stage/runner" -input "$stage/tst_Two.qml" >"$HOME/runner.log" 2>&1 &
for _ in {1..50}; do
    answers=$("$stage/trial" ui --all state 2>/dev/null) && (($(jq length <<<"$answers") == 2)) && break
    sleep 0.2
done
if [[ $(jq '[.[].driver] | unique | length' <<<"${answers:-[]}") != 2 ]]; then
    echo "driver_test: two drivers on one screen answer as: $(jq -c '[.[].driver]' <<<"${answers:-[]}")"
    tail -n 5 "$HOME/runner.log"
    exit 1
fi
for name in $(jq -r '.[].driver' <<<"$answers"); do
    "$stage/trial" ui --on "$name" state >/dev/null || { echo "driver_test: $name cannot be asked alone"; exit 1; }
done
echo "driver_test: ok"
