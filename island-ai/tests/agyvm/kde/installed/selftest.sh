#!/usr/bin/env bash
# What can be checked of the trial without a VM. Nothing of the host's desktop is
# touched: the steps run in bwrap with their own HOME and /run and no network.
# Needs bwrap, dbus-daemon, go; shellcheck and qmllint are used if there.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(realpath "$here/../../../../..")
failed=0
bad() { echo "FAIL: $*"; failed=1; }

for f in "$here"/*.sh; do bash -n "$f" || bad "syntax of ${f##*/}"; done
sh -n "$here/pre-pivot.sh" || bad "syntax of pre-pivot.sh"
if command -v shellcheck >/dev/null; then
    (cd "$here" && shellcheck -S warning ./*.sh) || bad shellcheck
else
    echo "shellcheck is not there: skipped"
fi

for test in checks edit_step queue_step scenarios evidence contract journal cycles; do
    bash "$here/${test}_test.sh" || bad "$test"
done
"$here/verdict_test.sh" || bad "verdict"
"$here/pack_test.sh" || bad "pack"
"$here/watch_test.sh" || bad "watch"
"$here/panel_test.sh" || bad "panel"
"$here/wallet_step_test.sh" || bad "wallet step"
"$here/setup_step_test.sh" || bad "setup steps"
# These two need namespaces of their own.
if unshare -Urmn true 2>/dev/null; then
    "$here/fill_test.sh" || bad "full disk"
    "$here/net_test.sh" || bad "network"
else
    echo "no user namespaces: the disk and network tests are skipped"
fi
if [[ -n ${ISLAND_QMLTESTRUNNER:-} ]]; then
    "$here/driver_test.sh" || bad "driver"
else
    echo "ISLAND_QMLTESTRUNNER is not set: the driver test is skipped"
fi

# The wallet, with the real ksecretd of this computer in a sandbox of its own.
if [[ -x /usr/bin/ksecretd ]] && command -v dbus-daemon >/dev/null; then
    bin=$(mktemp -d "${TMPDIR:-/var/tmp}/island-selftest.XXXXXXXX")
    (
        cd "$repo/island-ai" || exit 1
        export GOWORK=off GOPROXY=off CGO_ENABLED=0
        go build -p 4 -o "$bin/trial" ./tests/agyvm/kde/installed/trial && go build -p 4 -o "$bin/agy" ./tests/agyvm/kde/installed
    ) && "$here/wallet_test.sh" "$bin/trial" "$bin/agy" || bad "wallet"
    rm -r -- "$bin"
else
    echo "ksecretd is not there: the wallet test is skipped"
fi

# steps.list and the functions name the same steps.
listed=$(grep -v '^#' "$here/steps.list" | awk 'NF {gsub(/[-.]/, "_", $3); print "step_" $1 "_" $3}' | sort -u)
defined=$(grep -ohE '^step_[a-z0-9_]+' "$here"/steps-*.sh | sort -u)
[[ $listed == "$defined" ]] || bad "steps.list and the step functions differ: $(diff <(echo "$listed") <(echo "$defined") | grep '^[<>]' | tr '\n' ' ')"

(
    cd "$repo/island-ai" || exit 1
    export GOWORK=off GOPROXY=off GOFLAGS=-p=4
    [[ -z $(gofmt -l tests/agyvm/kde/installed) ]] || { echo "gofmt"; exit 1; }
    go vet ./tests/agyvm/kde/installed/... && env --default-signal=INT timeout 300 go test -race -count=1 ./tests/agyvm/kde/installed/...
) || bad "go"

# run.sh takes every listed step as one to run alone (it stops at the missing disk).
while read -r group _ step; do
    [[ $("$here/run.sh" /dev/null /dev/null "$group" "$step" 2>&1) == *"not a guest disk"* ]] || bad "run.sh refuses $group $step"
done < <(grep -v '^#' "$here/steps.list" | awk 'NF')

for group in life desktop setup:1 setup:2 broken:1 broken:2 broken:3 numbers slow; do
    stage=1
    [[ $group != *:* ]] || { stage=${group#*:} group=${group%:*}; }
    out=$(timeout 300 bwrap --unshare-all --die-with-parent --ro-bind / / --dev /dev --proc /proc \
        --tmpfs /home --tmpfs /run --tmpfs /tmp --ro-bind "$repo" "$repo" --clearenv \
        --setenv HOME /home/dry --setenv PATH /usr/bin --dir /home/dry \
        /usr/bin/bash "$here/dry.sh" "$here" "$group" "$stage" 2>&1)
    [[ ${out##*$'\n'} == DRY_END ]] || bad "dry $group $stage did not end: $(tail -n 3 <<<"$out")"
    ! grep -q '^DRY_TROUBLE' <<<"$out" || bad "dry $group $stage: $(grep '^DRY_TROUBLE' <<<"$out" | head -n 5)"
    ! grep -qE '^ISLAND_STEP .* PASS ' <<<"$out" || bad "dry $group $stage passed a step: $(grep ' PASS ' <<<"$out")"
    want=$(grep -cE "^$group $stage " "$here/steps.list")
    got=$(grep -cE "^ISLAND_STEP $group\.[^ ]+ (PASS|FAIL) n=[^ ]+ why=[^ ]+$" <<<"$out")
    [[ $want == "$got" && $(grep '^ISLAND_STEP' <<<"$out" | awk '{print $2}' | sort -u | wc -l) == "$want" ]] ||
        bad "dry $group $stage: $got lines for $want steps"
done

qmllint=$(command -v qmllint || command -v /usr/lib64/qt6/bin/qmllint)
if [[ -n $qmllint ]]; then
    "$qmllint" --unqualified disable --unresolved-type disable "$here"/driver/contents/ui/*.qml 2>&1 | grep -E '^Error' && bad qmllint
else
    echo "qmllint is not there: skipped"
fi

((failed)) && exit 1
echo "selftest: ok"
