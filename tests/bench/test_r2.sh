#!/usr/bin/env bash
# The Dock's trash and the Control Center's sound in a real plasmashell on two screens, each in its own
# sandbox, while the Rust agent works, dies, hangs and restarts. The sound is a private PipeWire with two
# null sinks. Usage: test_r2.sh AGENT_BINARY [--old]
# --old: widgets from before R2: only counts the helpers they start in 40 s, for comparison.
# Nothing here touches the running desktop.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AGENT="${1:-}"
[ -x "$AGENT" ] || { echo "Usage: $0 AGENT_BINARY [--old]" >&2; exit 2; }
OLD=0
[ "${2:-}" != "--old" ] || OLD=1
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
resolve_bench_out r2-bench

COMMON="$(cat <<'RUN'
set -u
cd "$BENCH_DIR"
FAILED=0
result() { echo "$1  $KIND: $2" | tee -a result.txt; [ "$1" = PASS ] || FAILED=1; }
check() { local name="$1"; shift; if "$@"; then result PASS "$name"; else result FAIL "$name"; fi; }

# Longest time the UI thread was busy without a pause.
cat > stall.py <<'PY'
import os, sys, time
pid, stop = sys.argv[1], sys.argv[2]
busy = lambda: int(open(f"/proc/{pid}/task/{pid}/schedstat").read().split()[0]) / 1e6
last_t, last, block, worst = time.monotonic(), busy(), 0.0, 0.0
while not os.path.exists(stop):
    time.sleep(0.005)
    now, b = time.monotonic(), busy()
    wall = (now - last_t) * 1000
    block = block + wall if b - last >= 0.75 * wall else 0.0
    worst = max(worst, block); last_t, last = now, b
print(f"{worst:.0f}")
PY
stall_begin() { rm -f stall.stop; python3 stall.py "$BENCH_SHELL_PID" "$BENCH_DIR/stall.stop" > stall.txt & STALL=$!; }
stall_end() { touch stall.stop; wait "$STALL"; local ms; ms="$(cat stall.txt)"; echo "      longest UI block: $ms ms"; [ "$ms" -lt 50 ]; }

# Every start of a helper or a tool is one line of starts.log.
touch starts.log
count_helper() {
    local file="$HOME/.local/share/plasma/plasmoids/$1/contents/code/$2.py"
    mv "$file" "${file%.py}_real.py"
    printf 'import os, runpy\nopen("%s", "a").write("%s\\n")\nrunpy.run_path(os.path.join(os.path.dirname(os.path.abspath(__file__)), "%s_real.py"), run_name="__main__")\n' \
        "$BENCH_DIR/starts.log" "$2" "$2" > "$file"
}
mkdir tools
for t in wpctl pactl kwriteconfig6; do
    printf '#!/bin/sh\necho %s >> "%s/starts.log"\nexec /usr/bin/%s "$@"\n' "$t" "$BENCH_DIR" "$t" > "tools/$t"
    chmod +x "tools/$t"
done
starts() { wc -l < starts.log; }
start_agent() { ./macosglass-agent --tool-dir "$BENCH_DIR/tools" >> agent.log 2>&1 & AGENT_PID=$!; }
kill_agent() { kill -KILL "$AGENT_PID"; wait "$AGENT_PID" 2> /dev/null; }

shown() { grep "SHOWN .*screen=$1 " shell.log | tail -n 1 | sed 's/.*screen=[^ ]* //'; }
# until_shown SECONDS PATTERN: on both screens
until_shown() {
    local end=$(( $(date +%s%3N) + $1 * 1000 ))
    while ! { shown Virtual-0 | grep -q -- "$2" && shown Virtual-1 | grep -q -- "$2"; }; do
        [ "$(date +%s%3N)" -lt "$end" ] || { echo "      shown: $(shown Virtual-0) | $(shown Virtual-1)"; return 1; }
        sleep 0.02
    done
}
ticks() { awk '{print $14 + $15}' "/proc/$1/stat"; }
idle() {
    sleep 8
    local before cpu own
    before="$(starts)"; cpu="$(ticks "$BENCH_SHELL_PID")"; own="$(ticks "$AGENT_PID")"
    sleep 40
    IDLE_STARTS=$(( $(starts) - before ))
    echo "      $KIND, 40 s idle: $IDLE_STARTS helpers and tools started;" \
        "plasmashell $(( $(ticks "$BENCH_SHELL_PID") - cpu )) ticks, agent $(( $(ticks "$AGENT_PID") - own )) ticks," \
        "agent $(awk '/VmRSS/{print $2}' "/proc/$AGENT_PID/status") kB" | tee -a result.txt
}
finish() {
    grep -E "macosglass.(dock|controlcenter).*(Error|undefined|loop|Unable)|AgentObject|AgentLink|macosglass.Agent" shell.log \
        | sort | uniq -c > qml-errors.txt
    [ -s qml-errors.txt ] && { result FAIL "QML messages"; head -5 qml-errors.txt; } || result PASS "no QML message"
    kill -0 "$BENCH_SHELL_PID" && result PASS "plasmashell is alive" || result FAIL "plasmashell died"
    exit "$FAILED"
}
kill "$BENCH_AGENT_PID"; wait "$BENCH_AGENT_PID" 2> /dev/null
RUN
)"

{ echo "KIND=trash OLD=$OLD"; echo "$COMMON"; cat <<'RUN'
FILES="$HOME/.local/share/Trash/files"
count_helper com.macosglass.dock trash_helper
start_agent
if [ "$OLD" = 1 ]; then idle; exit 0; fi
check "both screens use the agent" until_shown 20 "agent=true count=0 program=true"
mkdir -p "$FILES"
idle
[ "$IDLE_STARTS" -eq 0 ] && result PASS "nothing is started while idle" || result FAIL "$IDLE_STARTS starts while idle"
stall_begin
touch "$FILES/a"; check "a file is shown within 1 s" until_shown 1 "count=1 "
rm "$FILES/a"; check "its end is shown within 1 s" until_shown 1 "count=0 "
for n in $(seq 1 500); do : > "$FILES/n$n"; done
check "500 files are shown within 1 s" until_shown 1 "count=500 "
rm -r "$HOME/.local/share/Trash"; check "without a trash it is empty" until_shown 1 "count=0 "
mkdir -p "$FILES"; touch "$FILES/b"; check "a new trash is followed" until_shown 1 "count=1 "
check "no freeze while the agent works" stall_end
before="$(starts)"; stall_begin
kill_agent; touch "$FILES/c"
check "agent killed: Python counts within 3 s" until_shown 3 "agent=false count=2 program=false"
touch "$FILES/d"; check "agent killed: Python counts again within 17 s" until_shown 17 "count=3 "
[ "$(starts)" -gt "$before" ] && result PASS "the starts are counted" || result FAIL "no start was counted"
start_agent; check "agent back" until_shown 5 "agent=true count=3 program=true"
for n in $(seq 1 10); do kill_agent; start_agent; sleep 1; done
touch "$FILES/e"; check "after 10 restarts" until_shown 3 "agent=true count=4 "
check "no freeze around the restarts" stall_end
finish
RUN
} > "$OUT_BASE/trash.sh"

{ echo "KIND=audio OLD=$OLD"; echo "$COMMON"; cat <<'RUN'
if wpctl status > /dev/null 2>&1; then result FAIL "there is an audio server already"; exit 1; fi
pipewire > pipewire.log 2>&1 &
wireplumber > wireplumber.log 2>&1 &
pipewire-pulse > pulse.log 2>&1 &
for n in $(seq 1 100); do pactl info > /dev/null 2>&1 && break; sleep 0.1; done
pactl load-module module-null-sink sink_name=first > /dev/null
pactl load-module module-null-sink sink_name=second > /dev/null
for n in $(seq 1 50); do wpctl set-volume @DEFAULT_AUDIO_SINK@ 25% 2> /dev/null && break; sleep 0.1; done
SEQ=0
popup() { SEQ=$((SEQ + 1)); echo "$SEQ $1 Virtual-0" > cmd.tmp; mv cmd.tmp cmd; }
volume() { wpctl set-volume @DEFAULT_AUDIO_SINK@ "$1%"; }
count_helper com.macosglass.controlcenter audio_bridge
start_agent
if [ "$OLD" = 1 ]; then idle; exit 0; fi
check "both screens use the agent" until_shown 20 "agent=true volume=25 muted=false sinks=2 "
idle
[ "$IDLE_STARTS" -eq 0 ] && result PASS "nothing is started while idle" || result FAIL "$IDLE_STARTS starts while idle"
stall_begin
volume 33; check "a volume is shown within 1 s" until_shown 1 "volume=33 "
pactl set-sink-mute @DEFAULT_SINK@ 1; check "mute is shown within 1 s" until_shown 1 "muted=true "
pactl set-sink-mute @DEFAULT_SINK@ 0
for n in $(seq 1 100); do volume "$n"; done; volume 48
check "the last of 100 volumes is shown within 1 s" until_shown 1 "volume=48 muted=false "
check "no freeze while the agent works" stall_end
before="$(starts)"; stall_begin
volume 51; until_shown 1 "volume=51 "; kill_agent; sleep 0.5; volume 52
popup open; sleep 1
shown Virtual-0 | grep -q "agent=false volume=52 .*popup=true" && result PASS "agent killed: Python serves the popup" || result FAIL "agent killed: $(shown Virtual-0)"
[ "$(starts)" -gt "$before" ] && result PASS "the starts are counted" || result FAIL "no start was counted"
popup close
start_agent; check "agent back" until_shown 5 "agent=true volume=52 "
for n in $(seq 1 10); do kill_agent; start_agent; sleep 1; done
volume 53; check "after 10 restarts" until_shown 3 "agent=true volume=53 "
check "no freeze around the restarts" stall_end
stall_begin
kill -STOP "$AGENT_PID"; volume 54; popup open; sleep 11
shown Virtual-0 | grep -q "agent=false volume=54 " && result PASS "agent hangs: Python serves the popup" || result FAIL "agent hangs: $(shown Virtual-0)"
popup close
kill -CONT "$AGENT_PID"; volume 55; check "agent answers again" until_shown 3 "agent=true volume=55 "
check "no freeze while the agent hangs" stall_end
finish
RUN
} > "$OUT_BASE/audio.sh"

TRASH_DRIVER=(--driver "$SCRIPT_DIR/drivers/trash.qml")
AUDIO_DRIVER=(--driver "$SCRIPT_DIR/drivers/audio.qml")
[ "$OLD" = 0 ] || { TRASH_DRIVER=(); AUDIO_DRIVER=(); }
RC=0
"$SCRIPT_DIR/session.sh" --out "$OUT_BASE/trash" --widget dock --layout stacked --agent "$AGENT" \
    "${TRASH_DRIVER[@]}" --run "$OUT_BASE/trash.sh" --timeout 170 --keep \
    > "$OUT_BASE/trash.out" 2>&1 & TRASH=$!
"$SCRIPT_DIR/session.sh" --out "$OUT_BASE/audio" --widget controlcenter --layout stacked --agent "$AGENT" \
    "${AUDIO_DRIVER[@]}" --run "$OUT_BASE/audio.sh" --timeout 170 --keep \
    > "$OUT_BASE/audio.out" 2>&1 & AUDIO=$!
wait "$TRASH" || RC=1
wait "$AUDIO" || RC=1
cat "$OUT_BASE"/{trash,audio}/result.txt
grep -h "shown:\|UI block\|^INNER" "$OUT_BASE"/{trash,audio}.out
echo "$OUT_BASE rc=$RC"
exit "$RC"
