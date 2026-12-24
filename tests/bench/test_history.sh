#!/usr/bin/env bash
# Notification history benchmark in a real plasmashell on two virtual screens.
# Usage: test_history.sh [CASE...]
#   cases: memory scroll open burst-closed burst-open clear cycles kill restart
# Env:
#   BENCH_OUT    output folder (created if missing, must be empty)
#   BENCH_JOBS   max parallel sessions for non-timing cases (default 2, capped at 2)
#   BENCH_AGENT  agent binary (default $REPO_ROOT/agent/target/release/macosglass-agent)
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
SESSION_SH="$SCRIPT_DIR/session.sh"
DRIVER_QML="$SCRIPT_DIR/drivers/notifications.qml"
HISTORY_PY="$SCRIPT_DIR/history.py"

ALL_CASES=(memory scroll open burst-closed burst-open clear cycles kill restart)
CASES=("$@")
[ "${#CASES[@]}" -gt 0 ] || CASES=("${ALL_CASES[@]}")

for c in "${CASES[@]}"; do
    case " ${ALL_CASES[*]} " in
        *" $c "*) ;;
        *) echo "Error: unknown case: $c" >&2; exit 2 ;;
    esac
done
reject_duplicate_cases "${CASES[@]}"

MAX_JOBS="${BENCH_JOBS:-2}"
case "$MAX_JOBS" in ''|*[!0-9]*|0) echo "Error: invalid BENCH_JOBS: $MAX_JOBS" >&2; exit 2 ;; esac
if [ "$MAX_JOBS" -gt 2 ]; then
    MAX_JOBS=2
fi

HAS_STORE=0
if grep -q "fn seed_for_bench" "$REPO_ROOT/agent/src/history/store.rs" 2>/dev/null; then
    HAS_STORE=1
fi

DEFAULT_AGENT="$REPO_ROOT/agent/target/release/macosglass-agent"
AGENT=""
if [ "${BENCH_AGENT+set}" = "set" ]; then
    AGENT="$BENCH_AGENT"
    [ -x "$AGENT" ] || { echo "Error: BENCH_AGENT is not executable: $AGENT" >&2; exit 2; }
elif [ -x "$DEFAULT_AGENT" ]; then
    AGENT="$DEFAULT_AGENT"
elif [ "$HAS_STORE" -eq 1 ]; then
    echo "Error: agent not found at $DEFAULT_AGENT (set BENCH_AGENT)" >&2
    exit 2
fi

resolve_bench_out history-bench

SEED_DIR="$OUT_BASE/.seed"
cleanup_seed() {
    if [ -d "$SEED_DIR" ] && [ ! -L "$SEED_DIR" ]; then
        rm -r -- "$SEED_DIR"
    fi
}
trap cleanup_seed EXIT

need_seed_100=0
need_seed_5000=0
for c in "${CASES[@]}"; do
    case "$c" in
        memory) need_seed_100=1; need_seed_5000=1 ;;
        scroll|open|cycles|kill|restart) need_seed_5000=1 ;;
    esac
done

seed_db() {
    local rows="$1" dir="$2"
    mkdir -p "$dir" || exit 2
    echo "Seeding $rows rows in $dir ..." >&2
    HISTORY_SEED_DIR="$dir" HISTORY_SEED_ROWS="$rows" CARGO_BUILD_JOBS=8 \
        cargo test --offline --release --manifest-path "$REPO_ROOT/agent/Cargo.toml" \
        seed_for_bench -- --ignored --nocapture >&2 || {
        echo "Error: seed_for_bench failed for $rows rows" >&2
        exit 2
    }
    [ -f "$dir/history.db" ] || { echo "Error: missing $dir/history.db" >&2; exit 2; }
}

DB_100=""
DB_5000=""
if [ "$HAS_STORE" -eq 1 ]; then
    if [ "$need_seed_100" -eq 1 ]; then
        seed_db 100 "$SEED_DIR/100"
        DB_100="$SEED_DIR/100/history.db"
    fi
    if [ "$need_seed_5000" -eq 1 ]; then
        seed_db 5000 "$SEED_DIR/5000"
        DB_5000="$SEED_DIR/5000/history.db"
    fi
fi

PLASMA_VER="$(plasmashell --version 2>/dev/null | head -n 1 | tr -d '\r')"
[ -n "$PLASMA_VER" ] || PLASMA_VER="plasmashell (unknown)"

run_one_session() {
    local label="$1" case_name="$2" db="$3" timeout_s="$4" subarg="${5:-}"
    local cdir="$OUT_BASE/$label"
    local rscript="$OUT_BASE/.run-${label}.sh"
    local slog="$OUT_BASE/.sess-${label}.log"
    local -a extra=()
    [ -z "$AGENT" ] || extra+=(--agent "$AGENT")
    [ -z "$db" ] || extra+=(--history "$db")

    {
        echo "gdbus call --session -d org.kde.KWin -o /KWin -m org.kde.KWin.supportInformation > \"\$BENCH_DIR/kwin-info.txt\" 2>/dev/null || true"
        echo "cat > \"\$BENCH_DIR/history.py\" <<'HISTORYPY'"
        cat "$HISTORY_PY"
        echo 'HISTORYPY'
        echo "python3 \"\$BENCH_DIR/history.py\" run $case_name \"\$BENCH_SHELL_PID\" \"\$BENCH_DIR\"${subarg:+ $subarg}"
    } > "$rscript"

    "$SESSION_SH" --widget notifications --out "$cdir" --layout stacked --driver "$DRIVER_QML" \
        --run "$rscript" --timeout "$timeout_s" "${extra[@]}" > "$slog" 2>&1
    return $?
}

run_case() {
    local name="$1"
    local timeout_s=120 db="" rc=0
    case "$name" in
        burst-closed|burst-open|clear) timeout_s=240; db="" ;;
        cycles) timeout_s=240; db="$DB_5000" ;;
        scroll|open|kill|restart) timeout_s=120; db="$DB_5000" ;;
    esac
    run_one_session "$name" "$name" "$db" "$timeout_s"
    rc=$?
    local cdir="$OUT_BASE/$name" slog="$OUT_BASE/.sess-${name}.log"
    if [ ! -f "$cdir/history.json" ]; then
        fail_from_session "$name" "$rc" "$cdir" "$slog"
        return
    fi
    python3 "$HISTORY_PY" judge "$name" "$cdir/history.json" > "$OUT_BASE/.res-${name}" || return
    [ "$rc" -eq 0 ] || fail_from_session "$name" "$rc" "$cdir" "$slog"
}

run_memory_suite() {
    local -a items=(
        "memory-100-1:100:$DB_100"
        "memory-5000-1:5000:$DB_5000"
        "memory-100-2:100:$DB_100"
        "memory-5000-2:5000:$DB_5000"
        "memory-100-3:100:$DB_100"
        "memory-5000-3:5000:$DB_5000"
    )
    local item label rows db
    for item in "${items[@]}"; do
        IFS=: read -r label rows db <<< "$item"
        while [ "$(jobs -rp | wc -l)" -ge "$MAX_JOBS" ]; do
            wait -n
        done
        run_one_session "$label" memory "$db" 330 "$rows" &
    done
    wait
    python3 "$HISTORY_PY" combine-memory "$OUT_BASE/memory.json" \
        "$OUT_BASE/memory-100-1/history.json" \
        "$OUT_BASE/memory-100-2/history.json" \
        "$OUT_BASE/memory-100-3/history.json" \
        "$OUT_BASE/memory-5000-1/history.json" \
        "$OUT_BASE/memory-5000-2/history.json" \
        "$OUT_BASE/memory-5000-3/history.json"
    python3 "$HISTORY_PY" judge memory "$OUT_BASE/memory.json" > "$OUT_BASE/.res-memory" || true
}

# Partition requested cases: non-timing cases can run up to MAX_JOBS (<= 2); timing cases run alone.
HAS_MEMORY=0
PARALLEL_CASES=()
ALONE_CASES=()
for c in "${CASES[@]}"; do
    case "$c" in
        memory) HAS_MEMORY=1 ;;
        cycles|kill|restart) PARALLEL_CASES+=("$c") ;;
        scroll|open|burst-closed|burst-open|clear) ALONE_CASES+=("$c") ;;
    esac
done

if [ "$HAS_MEMORY" -eq 1 ]; then
    run_memory_suite
fi

for c in "${PARALLEL_CASES[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$MAX_JOBS" ]; do
        wait -n
    done
    run_case "$c" &
done
wait

for c in "${ALONE_CASES[@]}"; do
    run_case "$c"
done

RENDERER="$(python3 - "$OUT_BASE" <<'PYEOF'
import glob, os, re, sys
base = sys.argv[1]
info_files = sorted(glob.glob(os.path.join(base, "*", "kwin-info.txt")))
renderer = ""
comp_type = ""
for p in info_files:
    try:
        text = open(p, encoding="utf-8", errors="replace").read()
    except OSError:
        continue
    m_ren = re.search(r"OpenGL renderer string:\s*([^\n\\]+)", text)
    if m_ren:
        renderer = m_ren.group(1).strip()
    m_type = re.search(r"Compositing Type:\s*([^\n\\]+)", text)
    if m_type:
        comp_type = m_type.group(1).strip()
    if renderer or comp_type:
        break
if not renderer and not comp_type:
    print("renderer=unknown (check kwin-info.txt)")
else:
    detail = f"{comp_type}: {renderer}" if (comp_type and renderer) else (renderer or comp_type)
    if re.search(r"llvmpipe|softpipe|qpainter|software", detail, re.I):
        print(f"software rendering ({detail})")
    else:
        print(f"hardware rendering ({detail})")
PYEOF
)"

echo "Environment: $PLASMA_VER; 2 virtual screens (Virtual-1 1920x1080@1, Virtual-0 1920x1080@1.25); $RENDERER; agent=${AGENT:-none}"

FAILS=0
for c in "${CASES[@]}"; do
    line="$(cat "$OUT_BASE/.res-${c}" 2>/dev/null)"
    [ -n "$line" ] || line="FAIL $c: missing result"
    printf '%s\n' "$line"
    case "$line" in PASS\ *) ;; *) FAILS=$((FAILS + 1)) ;; esac
done
echo "Logs: $OUT_BASE" >&2
exit "$FAILS"
