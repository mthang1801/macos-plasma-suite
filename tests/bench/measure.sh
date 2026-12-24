#!/usr/bin/env bash
# Numbers for the README "Benchmarks" section. Nothing here touches the running desktop.
# Usage: measure.sh [--agent [BINARY]]
#   idle: plasmashell with stock panels and with the whole suite, two outputs, 3 cold starts each
#   open: time from the open call until KWin maps the window, 21 opens each (the first is cold)
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

AGENT=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --agent)
            if [ "$#" -ge 2 ] && [ "${2#-}" = "$2" ]; then
                AGENT="$2"; shift 2
            else
                AGENT="${BENCH_AGENT:-$REPO_ROOT/agent/target/release/macosglass-agent}"
                shift
            fi
            [ -x "$AGENT" ] || { echo "Error: agent not executable: $AGENT" >&2; exit 2; }
            ;;
        *) echo "Unknown argument: $1" >&2; exit 2 ;;
    esac
done

resolve_bench_out measure-bench
RUNS="${RUNS:-3}"
OPENS="${OPENS:-21}"
SETTLE="${SETTLE:-25}"
SAMPLE="${SAMPLE:-40}"

cat > "$OUT_BASE/idle.sh" <<EOF
sleep $SETTLE
python3 "\$BENCH_DIR/idle.py" "\$BENCH_SHELL_PID" $SAMPLE > "\$BENCH_DIR/idle.json"
EOF

cat > "$OUT_BASE/idle.py" <<'EOF'
import json, os, sys, time
pid, seconds = int(sys.argv[1]), float(sys.argv[2])
tick = os.sysconf("SC_CLK_TCK")
def cpu():
    f = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    return (int(f[11]) + int(f[12])) / tick, (int(f[13]) + int(f[14])) / tick
def ui():
    return int(open(f"/proc/{pid}/task/{pid}/schedstat").read().split()[0]) / 1e6
start, end = cpu(), time.monotonic() + seconds
t0 = last_t = time.monotonic(); last = ui(); block = worst = 0.0
while time.monotonic() < end:
    time.sleep(0.01)
    now, busy = time.monotonic(), ui()
    wall = (now - last_t) * 1000
    # The UI thread was busy for (almost) the whole slice: it could not draw or react.
    block = block + wall if busy - last >= 0.75 * wall else 0.0
    worst = max(worst, block); last, last_t = busy, now
own, kids = (b - a for a, b in zip(start, cpu()))
wall = time.monotonic() - t0
mem = sum(int(l.split()[1]) for l in open(f"/proc/{pid}/smaps_rollup") if l.startswith(("Private_Dirty", "Swap:")))
print(json.dumps({"mem_mb": mem / 1024, "cpu": 100 * own / wall, "helpers": 100 * kids / wall, "block_ms": worst}))
EOF

idle_run() {
    local d="$OUT_BASE/idle-$1-$2"
    local -a extra=()
    [ "$1" = "suite" ] && [ -n "$AGENT" ] && extra+=(--agent "$AGENT")
    mkdir "$d.run"
    # The session only sees its own folder, so the sampler travels inside the run script.
    { echo "cat > \"\$BENCH_DIR/idle.py\" <<'PY'"; cat "$OUT_BASE/idle.py"; echo PY; cat "$OUT_BASE/idle.sh"; } > "$d.run/run.sh"
    "$SCRIPT_DIR/session.sh" --out "$d" --widget "$1" --layout stacked --run "$d.run/run.sh" "${extra[@]}" > "$d.run/log" 2>&1 ||
        echo "FAIL idle $1 run $2: $(tail -n 1 "$d.run/log")"
}

open_run() {
    local d="$OUT_BASE/open-$1" driver="$SCRIPT_DIR/drivers/open_overlay.qml"
    local -a extra=()
    [ "$1" != "island" ] || driver="$SCRIPT_DIR/drivers/open_popup.qml"
    [ "$1" = "notifications" ] && [ -n "$AGENT" ] && extra+=(--agent "$AGENT")
    mkdir "$d.run"
    {
        printf '%s\n' "$RUN_HELPERS"
        cat <<EOF
wait_ready Virtual-0 1 30 || exit 1
for n in \$(seq 1 $OPENS); do
    wait_open_and_layer9 Virtual-0 \$n 15 open || exit 1
    wait_close_removed Virtual-0 "\$LAST_OPENED_ID" 10 || exit 1
    sleep 0.3
done
EOF
    } > "$d.run/run.sh"
    "$SCRIPT_DIR/session.sh" --out "$d" --widget "$1" --layout stacked --driver "$driver" --run "$d.run/run.sh" "${extra[@]}" > "$d.run/log" 2>&1 ||
        echo "FAIL open $1: $(tail -n 1 "$d.run/log")"
}

# One idle session at a time: parallel ones would disturb each other's CPU figures.
echo "Agent: ${AGENT:-none}"
for n in $(seq 1 "$RUNS"); do idle_run stock "$n"; idle_run suite "$n"; done
for w in island notifications visualintelligence dock; do open_run "$w"; done

python3 - "$OUT_BASE" <<'EOF'
import glob, json, re, statistics as st, sys
base = sys.argv[1]
print("idle     memory MB        CPU % of one core   helpers %        longest UI block ms")
for kind in ("stock", "suite"):
    r = [json.load(open(p)) for p in sorted(glob.glob(f"{base}/idle-{kind}-*/idle.json"))]
    if r:
        cell = lambda k, d: f"{st.median(x[k] for x in r):.{d}f} ({min(x[k] for x in r):.{d}f}-{max(x[k] for x in r):.{d}f})"
        print(f"{kind:8} {cell('mem_mb', 0):16} {cell('cpu', 1):19} {cell('helpers', 1):16} {cell('block_ms', 0)}   n={len(r)}")
print("\nopen                 first ms   then median ms   worst ms")
for w in ("island", "notifications", "visualintelligence", "dock"):
    t = []
    try:
        opens = [int(m) for m in re.findall(r"t=(\d+)\s+OPEN\s", open(f"{base}/open-{w}/shell.log", errors="replace").read())]
        added = [int(m) for m in re.findall(r"t=(\d+)\s+event=added\b.*layer=9", open(f"{base}/open-{w}/windows.log").read())]
    except OSError:
        continue
    for i, o in enumerate(opens):
        end = opens[i + 1] if i + 1 < len(opens) else float("inf")
        hit = [a for a in added if o <= a < end]
        if hit:
            t.append(hit[0] - o)
    if len(t) > 1:
        print(f"{w:20} {t[0]:8} {st.median(t[1:]):16.0f} {max(t[1:]):10}   n={len(t)}")
EOF
echo "Logs: $OUT_BASE" >&2
