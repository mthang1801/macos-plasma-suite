#!/usr/bin/env bash
# rehearse.sh: the history run of "run.sh ISO DISK history-check" with no VM, in
# a namespace with its own session bus and no network. The real tab, broker,
# worker loop, store and scripted agent; not the sandbox around the worker, not
# plasmashell and not the KDE save dialog.
# ISLAND_QMLTESTRUNNER names a qmltestrunner binary (Qt 6).
# ISLAND_DEMO_FORGET=1 must make the step "continue" fail.
set -euo pipefail
umask 077
runner=$(realpath -e "${ISLAND_QMLTESTRUNNER:?set it to a qmltestrunner binary}")
here=$(cd "$(dirname "$0")" && pwd)
repo=$(realpath "$here/../../../../..")
stage=$(mktemp -d /var/tmp/island-rehearse.XXXXXXXX)
trap 'rm -r -- "$stage"' EXIT
mkdir "$stage/tab"
cp "$here"/../interactive/*.{qml,js} "$stage/tab/"
rm -- "$stage"/tab/tst_*.qml
cp "$repo"/plasmoids/island/contents/ui/AiResize{Model,Handles}.qml "$here/tst_Rehearsal.qml" "$stage/tab/"
bash "$here/overlay-history.sh" "$stage/tab"
cp -- "$runner" "$stage/runner"
(cd "$repo/island-ai" && GOWORK=off GOPROXY=off CGO_ENABLED=0 go test -p 4 -c -o "$stage/broker.test" ./tests/agyvm)
echo "test:x:$(id -u):$(id -g):Test:/tmp/home:/bin/bash" >"$stage/passwd"
echo "test:x:$(id -g):" >"$stage/group"
timeout 180 bwrap --unshare-all --die-with-parent --new-session --clearenv --cap-drop ALL \
    --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
    --ro-bind /etc/fonts /etc/fonts --ro-bind /etc/ld.so.cache /etc/ld.so.cache \
    --ro-bind "$stage/passwd" /etc/passwd --ro-bind "$stage/group" /etc/group \
    --proc /proc --dev /dev --tmpfs /tmp --dir /tmp/home --dir /run --ro-bind "$stage" /stage --chdir /tmp \
    --setenv PATH /usr/bin --setenv LANG C.UTF-8 --setenv HOME /tmp/home --setenv XDG_RUNTIME_DIR /tmp/home \
    --setenv QT_QPA_PLATFORM offscreen --setenv QT_QUICK_BACKEND software \
    --setenv QT_QUICK_CONTROLS_STYLE "${STYLE:-Basic}" --setenv QT_FORCE_STDERR_LOGGING 1 \
    --setenv ISLAND_REHEARSE_TAB /stage/tab --setenv ISLAND_QMLTESTRUNNER /stage/runner \
    --setenv ISLAND_DEMO_FORGET "${ISLAND_DEMO_FORGET:-0}" \
    -- /usr/bin/dbus-run-session -- /stage/broker.test -test.run '^TestHistoryRehearsal$' -test.v -test.timeout 170s
