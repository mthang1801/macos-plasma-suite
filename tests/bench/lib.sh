#!/usr/bin/env bash
# Shared helpers for tests/bench/test_popup_screen.sh and tests/bench/test_overlay_screen.sh.

reject_duplicate_cases() {
    local dup
    dup="$(printf '%s\n' "$@" | sort | uniq -d | head -n 1)"
    if [ -n "$dup" ]; then
        echo "Error: duplicate case name: $dup" >&2
        exit 2
    fi
}

resolve_bench_out() {
    local prefix="${1:-island-bench}"
    if [ -n "${BENCH_OUT:-}" ]; then
        if [ -e "$BENCH_OUT" ]; then
            if [ ! -d "$BENCH_OUT" ]; then
                echo "Error: BENCH_OUT exists and is not a directory: $BENCH_OUT" >&2
                exit 2
            fi
            if [ -n "$(ls -A "$BENCH_OUT")" ]; then
                echo "Error: BENCH_OUT is not empty: $BENCH_OUT" >&2
                exit 2
            fi
        else
            mkdir -p "$BENCH_OUT" || exit 2
        fi
        OUT_BASE="$(cd "$BENCH_OUT" && pwd)"
    else
        OUT_BASE="$(mktemp -d "${TMPDIR:-/var/tmp}/${prefix}-XXXXXX")" || exit 2
    fi
}

read -r -d '' RUN_HELPERS <<'HEOF' || true
set -u
export KSCREEN_BACKEND_INPROCESS=1
CMD_SEQ=0

log_event() {
    printf 't=%s %s\n' "$(date +%s%3N)" "$*" >> "$BENCH_DIR/events.log"
}

send_cmd() {
    local action="$1" target="$2" open_id="${3:-}"
    CMD_SEQ=$((CMD_SEQ + 1))
    local line="${CMD_SEQ} ${action} ${target}${open_id:+ $open_id}"
    [ "$action" = "close" ] && log_event "CLOSE $target"
    printf '%s\n' "$line" > "$BENCH_DIR/cmd.tmp"
    mv "$BENCH_DIR/cmd.tmp" "$BENCH_DIR/cmd"
}

shell_alive() { kill -0 "$BENCH_SHELL_PID" 2>/dev/null; }

snapshot_outputs() {
    kscreen-doctor -o 2>/dev/null | sed -r 's/\x1b\[[0-9;]*m//g' > "$BENCH_DIR/outputs-${1}.txt"
}

wait_ready() {
    local screen="$1" min_count="${2:-1}" timeout_s="${3:-30}"
    local tries=$((timeout_s * 5)) i c=0
    for i in $(seq 1 "$tries"); do
        shell_alive || { echo "plasmashell died waiting for ready $screen" > "$BENCH_DIR/case-error.txt"; return 1; }
        c="$(grep -c "DRIVER ready screen=${screen}" "$BENCH_DIR/shell.log" 2>/dev/null || true)"
        [ "${c:-0}" -ge "$min_count" ] && return 0
        sleep 0.2
    done
    echo "timeout waiting for DRIVER ready screen=${screen} (count=${c:-0} < ${min_count})" > "$BENCH_DIR/case-error.txt"
    return 1
}

wait_open_and_layer9() {
    local screen="$1" open_id="$2" timeout_s="${3:-15}" action="${4:-open}"
    snapshot_outputs "$open_id"
    send_cmd "$action" "$screen" "$open_id"
    local tries=$((timeout_s * 10)) i open_line="" t_open added_id=""
    for i in $(seq 1 "$tries"); do
        shell_alive || { echo "plasmashell died waiting for OPEN ${open_id}" > "$BENCH_DIR/case-error.txt"; return 1; }
        open_line="$(grep -E "OPEN ${open_id} screen=${screen} " "$BENCH_DIR/shell.log" 2>/dev/null | tail -n 1 || true)"
        [ -n "$open_line" ] && break
        sleep 0.1
    done
    [ -n "$open_line" ] || { echo "timeout waiting for OPEN ${open_id} screen=${screen}" > "$BENCH_DIR/case-error.txt"; return 1; }
    t_open="$(printf '%s\n' "$open_line" | sed -n 's/.*t=\([0-9][0-9]*\) OPEN.*/\1/p')"
    for i in $(seq 1 "$tries"); do
        shell_alive || { echo "plasmashell died waiting for layer-9 added after OPEN ${open_id}" > "$BENCH_DIR/case-error.txt"; return 1; }
        added_id="$(awk -v t0="$t_open" '{
            t=""; ev=""; id=""; layer="";
            for (i=1;i<=NF;i++) {
                if ($i ~ /^t=/) t=substr($i,3);
                else if ($i ~ /^event=/) ev=substr($i,7);
                else if ($i ~ /^id=/) id=substr($i,4);
                else if ($i ~ /^layer=/) layer=substr($i,7);
            }
            if (ev=="added" && layer=="9" && (t+0) >= (t0+0)) { print id; exit; }
        }' "$BENCH_DIR/windows.log")"
        [ -n "$added_id" ] && break
        sleep 0.1
    done
    [ -n "$added_id" ] || { echo "timeout waiting for layer-9 added after OPEN ${open_id} (t=${t_open})" > "$BENCH_DIR/case-error.txt"; return 1; }
    LAST_OPENED_ID="$added_id"
    sleep 0.6
}

wait_close_removed() {
    local screen="$1" win_id="$2" timeout_s="${3:-10}"
    local rem_before rem_after tries=$((timeout_s * 10)) i
    rem_before="$(grep -c "event=removed id=${win_id} " "$BENCH_DIR/windows.log" 2>/dev/null || true)"
    send_cmd close "$screen"
    for i in $(seq 1 "$tries"); do
        shell_alive || { echo "plasmashell died waiting for close of ${win_id}" > "$BENCH_DIR/case-error.txt"; return 1; }
        rem_after="$(grep -c "event=removed id=${win_id} " "$BENCH_DIR/windows.log" 2>/dev/null || true)"
        if [ "${rem_after:-0}" -gt "${rem_before:-0}" ]; then
            sleep 0.3
            return 0
        fi
        sleep 0.1
    done
    echo "timeout waiting for removed event for id=${win_id}" > "$BENCH_DIR/case-error.txt"
    return 1
}

wait_output_state() {
    local name="$1" want="$2" timeout_s="${3:-15}"
    local tries=$((timeout_s * 5)) i line=""
    for i in $(seq 1 "$tries"); do
        line="$(kscreen-doctor -o 2>/dev/null | sed -r 's/\x1b\[[0-9;]*m//g' | awk -v n="$name" '
            /^Output:/ { cur = ($3 == n); next }
            cur && ($1 == "enabled" || $1 == "disabled") { print $1; exit }
        ')"
        [ "$line" = "$want" ] && return 0
        sleep 0.2
    done
    echo "timeout waiting for output $name to become $want (last='$line')" > "$BENCH_DIR/case-error.txt"
    return 1
}

run_kscreen() {
    local tag="$1"
    shift
    log_event "OUTCHANGE $tag"
    if ! kscreen-doctor "$@" >> "$BENCH_DIR/kscreen.log" 2>&1; then
        echo "kscreen-doctor failed at $tag: $*" > "$BENCH_DIR/case-error.txt"
        return 1
    fi
}

check_no_popup_on_dead_output() {
    local tag="$1"
    snapshot_outputs "$tag"
    python3 - "$BENCH_DIR/windows.log" "$BENCH_DIR/outputs-${tag}.txt" "$BENCH_DIR/case-error.txt" <<'PYEOF'
import re, sys
wlog, ofile, errfile = sys.argv[1], sys.argv[2], sys.argv[3]
enabled, cur = set(), None
for raw in open(ofile, encoding="utf-8", errors="replace"):
    line = raw.strip()
    m = re.match(r"^Output:\s+\d+\s+(\S+)", line)
    if m:
        cur = m.group(1)
    elif cur and line == "enabled":
        enabled.add(cur)
    elif cur and line == "disabled":
        enabled.discard(cur)
active = {}
for raw in open(wlog, encoding="utf-8", errors="replace"):
    parts = dict(tok.split("=", 1) for tok in raw.strip().split() if "=" in tok)
    ev, wid = parts.get("event"), parts.get("id")
    if ev == "removed":
        active.pop(wid, None)
    elif ev in ("added", "output", "geometry"):
        active[wid] = parts
bad = [f"id={w} output={p.get('output','none')} enabled={sorted(enabled)}"
       for w, p in active.items() if p.get("layer") == "9" and p.get("output", "none") not in enabled]
if bad:
    open(errfile, "w", encoding="utf-8").write("layer-9 popup on dead output: " + "; ".join(bad) + "\n")
    sys.exit(1)
PYEOF
}

record_pid_check() {
    local label="$1" expect_pid="$2"
    if [ "$BENCH_SHELL_PID" != "$expect_pid" ] || ! kill -0 "$expect_pid" 2>/dev/null; then
        echo "plasmashell pid changed or dead at $label (expected $expect_pid)" > "$BENCH_DIR/case-error.txt"
        return 1
    fi
    printf 'PID_OK %s %s\n' "$label" "$expect_pid" >> "$BENCH_DIR/checks.log"
}
HEOF

write_result() {
    local name="$1" status="$2" reason="${3:-}"
    if [ "$status" = "PASS" ]; then
        if [ -n "$reason" ]; then
            printf 'PASS %s: %s\n' "$name" "$reason" > "$OUT_BASE/.res-${name}"
        else
            printf 'PASS %s\n' "$name" > "$OUT_BASE/.res-${name}"
        fi
    else
        printf 'FAIL %s: %s\n' "$name" "$reason" > "$OUT_BASE/.res-${name}"
    fi
}

fail_from_session() {
    local name="$1" rc="$2" cdir="$3" slog="$4"
    local reason
    reason="$(cat "$cdir/case-error.txt" 2>/dev/null || tail -n 3 "$slog" | tr '\n' ' ')"
    write_result "$name" FAIL "session exit $rc: $reason"
}

run_cases_parallel() {
    local runner_fn="$1"
    shift
    local cases=("$@")
    local max_jobs=4
    local active_pids=()
    local c p remaining res_file line fails=0

    reap_one() {
        remaining=()
        for p in "${active_pids[@]}"; do
            if kill -0 "$p" 2>/dev/null; then
                remaining+=("$p")
            else
                wait "$p" || true
            fi
        done
        active_pids=("${remaining[@]}")
    }

    for c in "${cases[@]}"; do
        while [ "${#active_pids[@]}" -ge "$max_jobs" ]; do
            sleep 0.2
            reap_one
        done
        "$runner_fn" "$c" &
        active_pids+=("$!")
    done
    for p in "${active_pids[@]}"; do
        wait "$p" || true
    done

    for c in "${cases[@]}"; do
        res_file="$OUT_BASE/.res-${c}"
        if [ -f "$res_file" ]; then
            line="$(cat "$res_file")"
            printf '%s\n' "$line"
            case "$line" in PASS\ *) ;; *) fails=$((fails + 1)) ;; esac
        else
            printf 'FAIL %s: missing result\n' "$c"
            fails=$((fails + 1))
        fi
    done
    echo "Logs: $OUT_BASE" >&2
    return "$fails"
}
