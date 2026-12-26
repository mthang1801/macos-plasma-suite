#!/usr/bin/env bash
# ISLAND_QMLTESTRUNNER selects the Qt 6 runner. Run both event shapes by default.
set -euo pipefail

skip() {
    echo "skipped: $*" >&2
    exit 77
}

command -v g++ >/dev/null || skip "g++ is missing"
runner=$(command -v "${ISLAND_QMLTESTRUNNER:-qmltestrunner}") || skip "qmltestrunner is missing"
[[ -x "$runner" && -f "$runner" ]] || skip "qmltestrunner is not executable"

here=$(cd "$(dirname "$0")" && pwd)
tree=$(cd "$here/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
g++ -std=c++17 -shared -fPIC -pthread "$here/shim.cpp" -o "$work/shim.so"

trial() {
    local mode=$1 d="$work/$1" q
    local -a options=()
    if [[ $mode == cursor ]]; then options+=(IME_CURSOR=1); fi
    mkdir -p "$d"/{home,run,t/events}
    chmod 700 "$d/run"
    cp "$tree"/island-ai/ui/*.js "$tree"/plasmoids/island/contents/ui/{AiResizeModel,AiResizeHandles}.qml "$d/t/"
    for q in "$tree"/island-ai/ui/*.qml; do
        [[ ${q##*/} == tst_* ]] || cp "$q" "$d/t/"
    done
    cp "$here/tst_RealIme.qml" "$d/t/"
    echo "RealIme $mode (${STYLE:-Basic})"
    timeout 25 env -i PATH="$PATH" LANG=C.UTF-8 HOME="$d/home" TMPDIR="$d/home" \
        XDG_RUNTIME_DIR="$d/run" DBUS_SESSION_BUS_ADDRESS="unix:path=$d/none" \
        QT_QUICK_BACKEND=software QT_QPA_PLATFORM=offscreen QT_QUICK_CONTROLS_STYLE="${STYLE:-Basic}" \
        QML_XHR_ALLOW_FILE_WRITE=1 IME_DIR="$d/t/events" "${options[@]}" LD_PRELOAD="$work/shim.so" \
        "$runner" -input "$d/t" || status=$?
}

status=0
case ${1:-both} in
    both) trial format; trial cursor ;;
    format|cursor) trial "$1" ;;
    *) echo "usage: $0 [both|format|cursor]" >&2; exit 2 ;;
esac
exit "$status"
