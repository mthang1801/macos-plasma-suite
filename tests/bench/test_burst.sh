#!/usr/bin/env bash
# 200 notifications in 10 s against the Notification Center in a real plasmashell on two screens.
# Usage: test_burst.sh [--agent [BINARY]] [CASE...]   cases: closed open expanded open-after twice
# BENCH_OUT: output folder. BENCH_WIDGET: notifications (default) or suite. BENCH_JOBS: sessions
# at once (default 2). BENCH_AGENT: default agent binary for --agent. Nothing here touches the running desktop.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
SESSION_SH="$SCRIPT_DIR/session.sh"
DRIVER_QML="$SCRIPT_DIR/drivers/notifications.qml"
BURST_PY="$SCRIPT_DIR/burst.py"
WIDGET="${BENCH_WIDGET:-notifications}"
MAX_JOBS="${BENCH_JOBS:-2}"

ALL_CASES=(closed open expanded open-after twice)
AGENT=""
CASES=()
while [ "$#" -gt 0 ]; do
    case "$1" in
        --agent)
            if [ "$#" -ge 2 ] && [ "${2#-}" = "$2" ]; then
                case " ${ALL_CASES[*]} " in
                    *" $2 "*) AGENT="${BENCH_AGENT:-$REPO_ROOT/agent/target/release/macosglass-agent}"; shift ;;
                    *) AGENT="$2"; shift 2 ;;
                esac
            else
                AGENT="${BENCH_AGENT:-$REPO_ROOT/agent/target/release/macosglass-agent}"
                shift
            fi
            [ -x "$AGENT" ] || { echo "Error: agent not executable: $AGENT" >&2; exit 2; }
            ;;
        *) CASES+=("$1"); shift ;;
    esac
done
[ "${#CASES[@]}" -gt 0 ] || CASES=("${ALL_CASES[@]}")

for c in "${CASES[@]}"; do
    case " ${ALL_CASES[*]} " in
        *" $c "*) ;;
        *) echo "Error: unknown case: $c" >&2; exit 2 ;;
    esac
done
case "$WIDGET" in notifications|suite) ;; *) echo "Error: invalid BENCH_WIDGET: $WIDGET" >&2; exit 2 ;; esac

reject_duplicate_cases "${CASES[@]}"
resolve_bench_out burst-bench

run_case() {
    local name="$1"
    local cdir="$OUT_BASE/$name"
    local rscript="$OUT_BASE/.run-${name}.sh"
    local slog="$OUT_BASE/.sess-${name}.log"
    local rc=0
    local -a extra=()
    local burst_flag=""
    if [ -n "$AGENT" ]; then
        extra+=(--agent "$AGENT")
        burst_flag=" --agent"
    fi

    # The session hides $HOME and /tmp, so burst.py travels inside the run script.
    {
        echo "cat > \"\$BENCH_DIR/burst.py\" <<'BURSTPY'"
        cat "$BURST_PY"
        echo 'BURSTPY'
        echo "python3 \"\$BENCH_DIR/burst.py\" run $name \"\$BENCH_SHELL_PID\" \"\$BENCH_DIR\"$burst_flag"
    } > "$rscript"

    "$SESSION_SH" --widget "$WIDGET" --out "$cdir" --layout stacked --driver "$DRIVER_QML" \
        --run "$rscript" --timeout 240 "${extra[@]}" > "$slog" 2>&1
    rc=$?

    if [ ! -f "$cdir/burst.json" ]; then
        fail_from_session "$name" "$rc" "$cdir" "$slog"
        return
    fi
    python3 "$BURST_PY" judge "$name" "$cdir/burst.json" > "$OUT_BASE/.res-${name}" ||
        return
    [ "$rc" -eq 0 ] || fail_from_session "$name" "$rc" "$cdir" "$slog"
}

for c in "${CASES[@]}"; do
    while [ "$(jobs -rp | wc -l)" -ge "$MAX_JOBS" ]; do
        wait -n
    done
    run_case "$c" &
done
wait

FAILS=0
for c in "${CASES[@]}"; do
    line="$(cat "$OUT_BASE/.res-${c}" 2>/dev/null)"
    [ -n "$line" ] || line="FAIL $c: missing result"
    printf '%s\n' "$line"
    case "$line" in PASS\ *) ;; *) FAILS=$((FAILS + 1)) ;; esac
done
echo "Logs: $OUT_BASE" >&2
exit "$FAILS"
