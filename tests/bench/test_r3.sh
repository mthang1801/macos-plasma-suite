#!/usr/bin/env bash
# The Top Bar, the Control Center and the Notification Center in a real plasmashell on two screens, with
# KDE's kded6 and an application with a menu (KWrite), each run in its own sandbox: with the widgets from
# before R3, which keep one Python process per Top Bar, with the new ones, with the new ones and the
# agent of before, and with the old ones and the new agent.
# Usage: test_r3.sh AGENT_BINARY OLD_AGENT_BINARY [OLD_REVISION]
# BENCH_KINDS="old new": only these of the four.
# Nothing here touches the running desktop.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
AGENT="${1:-}"
OLD_AGENT="${2:-}"
OLD_REVISION="${3:-d7742c8}"
[ -x "$AGENT" ] && [ -x "$OLD_AGENT" ] || { echo "Usage: $0 AGENT_BINARY OLD_AGENT_BINARY [OLD_REVISION]" >&2; exit 2; }
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
resolve_bench_out r3-bench
mkdir "$OUT_BASE/old-source"
git -C "$REPO_ROOT" archive "$OLD_REVISION" plasmoids shared scripts | tar -x -C "$OUT_BASE/old-source" || exit 2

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

# Every start of a helper is one line of starts.log.
touch starts.log
count_helper() {
    local file="$HOME/.local/share/plasma/plasmoids/com.macosglass.$1/contents/code/$2.py"
    mv "$file" "${file%.py}_real.py"
    printf 'import os, runpy, sys\nopen("%s", "a").write("%s " + " ".join(sys.argv[1:2]) + "\\n")\nrunpy.run_path(os.path.join(os.path.dirname(os.path.abspath(__file__)), "%s_real.py"), run_name="__main__")\n' \
        "$BENCH_DIR/starts.log" "$2" "$2" > "$file"
}
count_helper topbar appmenu_bridge
count_helper notifications widgets_helper
for h in audio_bridge system_services_probe theme_switcher suite_glass_sync; do count_helper controlcenter "$h"; done
starts() { wc -l < starts.log; }

owner() { gdbus call --session -d org.freedesktop.DBus -o /org/freedesktop/DBus -m org.freedesktop.DBus.GetNameOwner "$1" 2> /dev/null; }
owned() { owner "$1" > /dev/null; }
free() { ! owned "$1"; }
holders() { pgrep -fc "appmenu_bridge.py.* hold-view" ; }
held() { [ "$(holders)" -eq "$HOLDERS" ] && owned org.kde.kappmenuview; }
kb() { awk '/^Pss:|^Private_Dirty:/{print $1 $2}' "/proc/$1/smaps_rollup" 2> /dev/null | tr '\n' ' '; }
memory() {
    local pid
    for pid in $(pgrep -f "appmenu_bridge.py.* hold-view"); do echo "      $KIND holder $pid: $(kb "$pid")kB"; done
    echo "      $KIND agent: $(kb "$BENCH_AGENT_PID")kB"
}
shown() { grep "SHOWN .*screen=$1 " shell.log | tail -n 1 | sed 's/.*screen=[^ ]* //'; }
says() { shown "$1" | grep -q -- "$2"; }
SEQ=0
send() { SEQ=$((SEQ + 1)); echo "$SEQ $*" > cmd.tmp; mv cmd.tmp cmd; }
remove_bar() {
    gdbus call --session -d org.kde.plasmashell -o /PlasmaShell -m org.kde.PlasmaShell.evaluateScript \
        "panels().filter(function(p){return p.screen===$1}).forEach(function(p){p.widgets().forEach(function(w){if(w.type==='com.macosglass.topbar')w.remove()})})" > /dev/null
}

# The helpers that ran before they were counted started again with the widgets; begin from a new shell.
gone() { ! kill -0 "$BENCH_SHELL_PID" 2> /dev/null; }
kill "$BENCH_SHELL_PID"
until_true 20 gone && until_true 5 free org.kde.plasmashell || result FAIL "the first plasmashell did not end"
until_true 5 free org.kde.kappmenuview || result FAIL "the view is still held without a plasmashell"
kded6 > kded.log 2>&1 &
check "kded6 has its menu module" until_true 10 owned org.kde.kded6
: > starts.log
QML_XHR_ALLOW_FILE_READ=1 plasmashell --no-respawn > shell.log 2>&1 &
echo $! > shell.pid
BENCH_SHELL_PID=$!
check "$HOLDERS Python processes hold the view" until_true 25 held
check "KDE's registrar is there" until_true 10 owned com.canonical.AppMenu.Registrar
sleep 4
[ "$(holders)" -eq "$HOLDERS" ] && result PASS "still $HOLDERS holders" || result FAIL "$(holders) holders"
memory | tee -a result.txt

dbus-monitor --session "type='method_call',interface='com.canonical.dbusmenu',member='Event'" > clicks.log 2>&1 &
MONITOR=$!
kwrite > kwrite.log 2>&1 &
APP=$!
shows_menu() { says Virtual-0 "native=true menus=\[File|Edit|" || says Virtual-1 "native=true menus=\[File|Edit|"; }
check "the menu of KWrite is shown" until_true 20 shows_menu
SCREEN=Virtual-0; says Virtual-0 "native=true" || SCREEN=Virtual-1
send menu "$SCREEN" File
opened() { says "$SCREEN" "items=\[New|"; }
check "its File menu has its entries" until_true 5 opened
send item "$SCREEN" New
clicks() { grep -c 'string "clicked"' clicks.log; }
clicked() { [ "$(clicks)" -ge 1 ]; }
check "a click arrives" until_true 5 clicked
sleep 2
[ "$(clicks)" -eq 1 ] && result PASS "it arrived once" || result FAIL "it arrived $(clicks) times"
kill "$APP" "$MONITOR"

if [ "$KIND" = new ]; then
    # Each Control Center asks its probe once as it starts, in case that no agent answers.
    others() { grep -v "^system_services_probe" starts.log | sort | uniq -c | tr '\n' ';'; }
    BEFORE="$(starts)"
    [ "$BEFORE" -le 2 ] && [ -z "$(others)" ] && result PASS "no Python was started for the menu, $BEFORE probes at the start" \
        || result FAIL "started: $(sort starts.log | uniq -c | tr '\n' ';')"
    sleep 60
    [ "$(starts)" -eq "$BEFORE" ] && result PASS "no Python was started in 60 s" || result FAIL "started: $(sort starts.log | uniq -c | tr '\n' ';')"
    PYTHONS="$(pgrep -fc 'python3? .*plasmoids')"
    [ "$PYTHONS" -eq 0 ] && result PASS "no Python process of a widget is left" || result FAIL "$PYTHONS Python processes: $(pgrep -af 'python3? .*plasmoids')"
fi
remove_bar 0; sleep 2
check "one bar removed: the view stays held" owned org.kde.kappmenuview
remove_bar 1
check "both removed: the view is free" until_true 5 free org.kde.kappmenuview
[ "$(holders)" -eq 0 ] && result PASS "no holder is left" || result FAIL "$(holders) holders left"
memory | tee -a result.txt
grep -E "macosglass.(topbar|controlcenter|notifications).*(Error|undefined|loop|Unable)|AgentObject|AgentLink|AgentProgram|MenuBridge|macosglass.Agent" shell.log \
    | sort | uniq -c > qml-errors.txt
[ -s qml-errors.txt ] && { result FAIL "QML messages"; head -5 qml-errors.txt; } || result PASS "no QML message"
kill -0 "$BENCH_SHELL_PID" && result PASS "plasmashell is alive" || result FAIL "plasmashell died"
exit "$FAILED"
RUN
)"

RC=0
declare -A JOBS
start() {
    local kind="$1" holders="$2" source="$3" agent="$4"
    { echo "KIND=$kind HOLDERS=$holders"; echo "$RUN"; } > "$OUT_BASE/$kind.sh"
    "$SCRIPT_DIR/session.sh" --out "$OUT_BASE/$kind" --widget bar --layout stacked --source "$source" --agent "$agent" \
        --driver "$SCRIPT_DIR/drivers/menu.qml" --run "$OUT_BASE/$kind.sh" --timeout 230 --keep \
        > "$OUT_BASE/$kind.out" 2>&1 & JOBS[$kind]=$!
}
run_kind() {
    case "$1" in
        old) start old 2 "$OUT_BASE/old-source" "$OLD_AGENT" ;;
        new) start new 0 "$REPO_ROOT" "$AGENT" ;;
        new-widgets-old-agent) start "$1" 2 "$REPO_ROOT" "$OLD_AGENT" ;;
        old-widgets-new-agent) start "$1" 2 "$OUT_BASE/old-source" "$AGENT" ;;
        *) echo "Error: no such kind: $1" >&2; exit 2 ;;
    esac
}
# Two at a time.
read -ra KINDS <<< "${BENCH_KINDS:-old new new-widgets-old-agent old-widgets-new-agent}"
for ((n = 0; n < ${#KINDS[@]}; n += 2)); do
    for kind in "${KINDS[@]:n:2}"; do run_kind "$kind"; done
    for kind in "${KINDS[@]:n:2}"; do wait "${JOBS[$kind]}" || RC=1; done
done
for kind in "${KINDS[@]}"; do
    cat "$OUT_BASE/$kind/result.txt" || RC=1
    grep "^INNER" "$OUT_BASE/$kind.out"
done
echo "$OUT_BASE rc=$RC"
exit "$RC"
