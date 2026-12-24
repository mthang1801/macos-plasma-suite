#!/usr/bin/env bash
# Visual Intelligence in a real plasmashell on two screens, each run in its own sandbox: with the agent,
# with an agent from before R4, and without one. Spectacle is a stub that gives a drawn picture.
# Usage: test_r4.sh AGENT_BINARY OLD_AGENT_BINARY
# Nothing here touches the running desktop.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AGENT="${1:-}"
OLD_AGENT="${2:-}"
[ -x "$AGENT" ] && [ -x "$OLD_AGENT" ] || { echo "Usage: $0 AGENT_BINARY OLD_AGENT_BINARY" >&2; exit 2; }
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
resolve_bench_out r4-bench
# The sandbox has a home of its own, without this repository.
cp "$REPO_ROOT/plasmoids/visualintelligence/contents/code/vi_engine.py" "$OUT_BASE/vi_engine.py" || exit 2

RUN="$(cat <<'RUN'
set -u
cd "$BENCH_DIR"
FAILED=0
result() { echo "$1  $KIND: $2" | tee -a result.txt; [ "$1" = PASS ] || FAILED=1; }
check() { local name="$1"; shift; if "$@"; then result PASS "$name"; else result FAIL "$name"; fi; }
until_true() {
    local end=$(( $(date +%s%3N) + $1 * 1000 )); shift
    until "$@"; do [ "$(date +%s%3N)" -lt "$end" ] || return 1; sleep 0.05; done
}

# Every start of the helper is one line of starts.log.
CODE="$HOME/.local/share/plasma/plasmoids/com.macosglass.visualintelligence/contents/code"
printf 'import runpy, sys\nopen("%s", "a").write(" ".join(sys.argv[1:2]) + "\\n")\nrunpy.run_path("%s", run_name="__main__")\n' \
    "$BENCH_DIR/starts.log" "$REAL_ENGINE" > "$CODE/vi_engine.py"
mkdir stubs
printf '#!/bin/sh\nfor file; do :; done\ncp "%s/page.png" "$file"\n' "$BENCH_DIR" > stubs/spectacle
chmod +x stubs/spectacle
/usr/bin/python3 - <<'PY'
from PIL import Image, ImageDraw, ImageFont
image = Image.new("RGB", (1920, 1080), "#1e1e1e")
pen = ImageDraw.Draw(image)
for n in range(20):
    pen.text((60, 40 + n * 50), f"Line {n}: visit https://example.com/p/{n}", font=ImageFont.load_default(24), fill="#dddddd")
image.save("page.png")
PY

gone() { ! kill -0 "$BENCH_SHELL_PID" 2> /dev/null; }
free() { ! gdbus call --session -d org.freedesktop.DBus -o /org/freedesktop/DBus -m org.freedesktop.DBus.GetNameOwner org.kde.plasmashell > /dev/null 2>&1; }
kill "$BENCH_SHELL_PID"
until_true 20 gone && until_true 5 free || result FAIL "the first plasmashell did not end"
: > starts.log
PATH="$BENCH_DIR/stubs:$PATH" QML_XHR_ALLOW_FILE_READ=1 plasmashell --no-respawn > shell.log 2>&1 &
echo $! > shell.pid
BENCH_SHELL_PID=$!

shown() { grep "SHOWN .*screen=$1 " shell.log | tail -n 1; }
says() { shown "$1" | grep -q -- "$2"; }
SEQ=0
send() { SEQ=$((SEQ + 1)); echo "$SEQ $*" > cmd.tmp; mv cmd.tmp cmd; }
for screen in Virtual-0 Virtual-1; do
    check "the widget of $screen knows the languages" until_true 25 says "$screen" "langs=eng"
done
for screen in Virtual-0 Virtual-1; do
    send go "$screen"
    check "$screen: the text of the upper half" until_true 15 says "$screen" "phase=results overlay=true .*crop=1920x540 .*text=Line_0:_visit_https://example.com/p/"
    check "$screen: it is copied" until_true 5 says "$screen" "toast=Copied_to_clipboard"
    send close
    check "$screen: closed" until_true 5 says "$screen" "overlay=false"
done
sleep 1
grep -o "TOOK .*" shell.log | tee -a result.txt
STARTS="$(sort starts.log | uniq -c | tr -s ' \n' ' ')"
if [ "$KIND" = agent ]; then
    [ ! -s starts.log ] && result PASS "no Python was started" || result FAIL "Python was started:$STARTS"
    echo "      agent at the end: $(awk '/^Pss:/{print $2}' "/proc/$BENCH_AGENT_PID/smaps_rollup") kB" | tee -a result.txt
else
    [ "$STARTS" = " 2 analyze 2 capture 2 copy-text 2 langs " ] && result PASS "Python answered each request once" \
        || result FAIL "Python was started:$STARTS"
fi
[ -z "$(find "${XDG_RUNTIME_DIR:?}/macos-visual-intelligence" -name '*.ini')" ] && result PASS "no request is left" || result FAIL "requests are left"
grep -E "macosglass.visualintelligence.*(Error|undefined|loop|Unable)|AgentObject|AgentLink|macosglass.Agent" shell.log \
    | sort | uniq -c > qml-errors.txt
[ -s qml-errors.txt ] && result FAIL "$(cat qml-errors.txt)" || result PASS "no error of the widget in the log"
exit "$FAILED"
RUN
)"

RC=0
declare -A JOBS
for kind in agent older-agent no-agent; do
    { echo "KIND=$kind REAL_ENGINE='$OUT_BASE/vi_engine.py'"; echo "$RUN"; } > "$OUT_BASE/$kind.sh"
    case "$kind" in
        agent) WITH=(--agent "$AGENT") ;;
        older-agent) WITH=(--agent "$OLD_AGENT") ;;
        *) WITH=() ;;
    esac
    "$SCRIPT_DIR/session.sh" --out "$OUT_BASE/$kind" --widget visualintelligence --layout stacked "${WITH[@]}" \
        --driver "$SCRIPT_DIR/drivers/vision.qml" --run "$OUT_BASE/$kind.sh" --timeout 150 --keep \
        > "$OUT_BASE/$kind.out" 2>&1 & JOBS[$kind]=$!
done
for kind in agent older-agent no-agent; do
    wait "${JOBS[$kind]}" || RC=1
    cat "$OUT_BASE/$kind/result.txt" || RC=1
    grep "^INNER" "$OUT_BASE/$kind.out"
done
echo "$OUT_BASE rc=$RC"
exit "$RC"
