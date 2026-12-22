#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SESSION_SH="$SCRIPT_DIR/session.sh"
DRIVER_QML="$SCRIPT_DIR/drivers/open_popup.qml"
JUDGE_PY="$SCRIPT_DIR/judge_opens.py"

ALL_CASES=(
    first-open-lower
    first-open-upper
    first-open-swapped
    first-open-right
    reopen
    single
    short-panel
    layout-change
    hot-unplug
    isolated
    nothing-left
)

CASES=("$@")
[ "${#CASES[@]}" -gt 0 ] || CASES=("${ALL_CASES[@]}")

# Reject duplicate case names
DUP_CASE="$(printf '%s\n' "${CASES[@]}" | sort | uniq -d | head -n 1)"
if [ -n "$DUP_CASE" ]; then
    echo "Error: duplicate case name: $DUP_CASE" >&2
    exit 2
fi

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
    OUT_BASE="$(mktemp -d "${TMPDIR:-/var/tmp}/island-bench-XXXXXX")" || exit 2
fi

# Capture live plasmashell PIDs only in our own PID namespace so parallel benches never interfere.
LIVE_SHELL_PIDS="$(python3 - <<'PYEOF'
import os
self_ns = os.readlink("/proc/self/ns/pid")
pids = []
for e in os.listdir("/proc"):
    if not e.isdigit():
        continue
    try:
        if os.readlink(f"/proc/{e}/ns/pid") != self_ns:
            continue
        comm = open(f"/proc/{e}/comm", encoding="utf-8", errors="replace").read().strip()
        if comm == "plasmashell":
            pids.append(int(e))
    except OSError:
        continue
print(" ".join(str(p) for p in sorted(pids)))
PYEOF
)"

scan_bench_env() {
    python3 - "$1" <<'PYEOF'
import os, sys
target = f"ISLAND_BENCH_DIR={sys.argv[1]}".encode()
found = []
for e in os.listdir("/proc"):
    if not e.isdigit():
        continue
    try:
        data = open(f"/proc/{e}/environ", "rb").read()
        if target not in data.split(b"\0"):
            continue
        comm = open(f"/proc/{e}/comm", encoding="utf-8", errors="replace").read().strip()
        found.append(f"{e}:{comm}")
    except OSError:
        continue
print(" ".join(found))
PYEOF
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
    local screen="$1" open_id="$2" timeout_s="${3:-15}"
    snapshot_outputs "$open_id"
    send_cmd open "$screen" "$open_id"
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
        printf 'PASS %s\n' "$name" > "$OUT_BASE/.res-${name}"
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

# Data table: name|layout|panel|expected_opens|body
case_spec() {
    case "$1" in
        first-open-lower)
            echo "stacked|full|1"
            cat <<'EOF'
wait_ready Virtual-0 1 30 || exit 1
wait_open_and_layer9 Virtual-0 1 15 || exit 1
EOF
            ;;
        first-open-upper)
            echo "stacked|full|1"
            cat <<'EOF'
wait_ready Virtual-1 1 30 || exit 1
wait_open_and_layer9 Virtual-1 1 15 || exit 1
EOF
            ;;
        first-open-swapped)
            echo "swapped|full|1"
            cat <<'EOF'
wait_ready Virtual-1 1 30 || exit 1
wait_open_and_layer9 Virtual-1 1 15 || exit 1
EOF
            ;;
        first-open-right)
            echo "side|full|1"
            cat <<'EOF'
wait_ready Virtual-0 1 30 || exit 1
wait_open_and_layer9 Virtual-0 1 15 || exit 1
EOF
            ;;
        reopen)
            echo "stacked|full|2"
            cat <<'EOF'
wait_ready Virtual-0 1 30 || exit 1
wait_open_and_layer9 Virtual-0 1 15 || exit 1
wait_close_removed Virtual-0 "$LAST_OPENED_ID" 10 || exit 1
wait_open_and_layer9 Virtual-0 2 15 || exit 1
EOF
            ;;
        single)
            echo "single|full|1"
            cat <<'EOF'
SINGLE_OUT="$(kscreen-doctor -o 2>/dev/null | sed -r 's/\x1b\[[0-9;]*m//g' | awk '/^Output:/{print $3; exit}')"
[ -n "$SINGLE_OUT" ] || { echo "no single output" > "$BENCH_DIR/case-error.txt"; exit 1; }
wait_ready "$SINGLE_OUT" 1 30 || exit 1
wait_open_and_layer9 "$SINGLE_OUT" 1 15 || exit 1
EOF
            ;;
        short-panel)
            echo "stacked|short|1"
            cat <<'EOF'
wait_ready Virtual-0 1 30 || exit 1
wait_open_and_layer9 Virtual-0 1 15 || exit 1
EOF
            ;;
        layout-change)
            echo "stacked|full|2"
            cat <<'EOF'
wait_ready Virtual-0 1 30 || exit 1
wait_open_and_layer9 Virtual-0 1 15 || exit 1
wait_close_removed Virtual-0 "$LAST_OPENED_ID" 10 || exit 1
run_kscreen layout-swap \
    output.Virtual-0.position.0,0 output.Virtual-0.scale.1.25 output.Virtual-0.priority.1 \
    output.Virtual-1.position.0,1080 output.Virtual-1.scale.1 output.Virtual-1.priority.2 || exit 1
sleep 2
wait_open_and_layer9 Virtual-0 2 15 || exit 1
EOF
            ;;
        hot-unplug)
            echo "stacked|full|3"
            cat <<'EOF'
# Proves: (1) logical disable via kscreen-doctor, (2) no layer-9 popup left on a
# disabled output, (3) same plasmashell PID survives disable/re-enable, and
# (4) popup reopens cleanly on Virtual-0 after each re-enable (readiness timeout fails).
ORIG_PID="$BENCH_SHELL_PID"
wait_ready Virtual-0 1 30 || exit 1
wait_open_and_layer9 Virtual-0 1 15 || exit 1

run_kscreen disable-1 output.Virtual-0.disable || exit 1
wait_output_state Virtual-0 disabled 15 || exit 1
sleep 2
check_no_popup_on_dead_output dead-open || exit 1
record_pid_check dead-open "$ORIG_PID" || exit 1

READY_COUNT="$(grep -c 'DRIVER ready screen=Virtual-0' "$BENCH_DIR/shell.log" 2>/dev/null || true)"
run_kscreen enable-1 output.Virtual-0.enable output.Virtual-0.position.0,1080 output.Virtual-0.scale.1.25 output.Virtual-0.priority.1 || exit 1
wait_output_state Virtual-0 enabled 15 || exit 1
wait_ready Virtual-0 "$((READY_COUNT + 1))" 15 || exit 1
wait_open_and_layer9 Virtual-0 2 15 || exit 1
wait_close_removed Virtual-0 "$LAST_OPENED_ID" 10 || exit 1

run_kscreen disable-2 output.Virtual-0.disable || exit 1
wait_output_state Virtual-0 disabled 15 || exit 1
sleep 2
check_no_popup_on_dead_output dead-closed || exit 1
record_pid_check dead-closed "$ORIG_PID" || exit 1

READY_COUNT="$(grep -c 'DRIVER ready screen=Virtual-0' "$BENCH_DIR/shell.log" 2>/dev/null || true)"
run_kscreen enable-2 output.Virtual-0.enable output.Virtual-0.position.0,1080 output.Virtual-0.scale.1.25 output.Virtual-0.priority.1 || exit 1
wait_output_state Virtual-0 enabled 15 || exit 1
wait_ready Virtual-0 "$((READY_COUNT + 1))" 15 || exit 1
wait_open_and_layer9 Virtual-0 3 15 || exit 1
EOF
            ;;
        *)
            return 1
            ;;
    esac
}

run_case() {
    local name="$1"
    local cdir="$OUT_BASE/$name"
    local rscript="$OUT_BASE/.run-${name}.sh"
    local slog="$OUT_BASE/.sess-${name}.log"
    local rc=0 reason=""

    if [ "$name" = "isolated" ]; then
        local canary="$HOME/.macos-glass-bench-canary-$$-${RANDOM}"
        trap 'rm -f "$canary"' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        : > "$canary" || { write_result "$name" FAIL "cannot create canary $canary"; return; }
        cat > "$rscript" <<EOF
set -u
FAILS=""
timeout 2 bash -c '</dev/tcp/127.0.0.1/18765' 2>/dev/null && FAILS="\${FAILS} port_18765_open"
[ -e /run/dbus/system_bus_socket ] && FAILS="\${FAILS} system_bus_visible"
[ -e /run/systemd ] && FAILS="\${FAILS} run_systemd_visible"
[ -e "$canary" ] && FAILS="\${FAILS} home_canary_visible"
if touch /usr/.macos-glass-bench-write-test 2>/dev/null; then
    rm -f /usr/.macos-glass-bench-write-test 2>/dev/null || true
    FAILS="\${FAILS} usr_writable"
fi
[ -z "\$FAILS" ] || { echo "\$FAILS" > "\$BENCH_DIR/case-error.txt"; exit 1; }
EOF
        "$SESSION_SH" --out "$cdir" --layout single --panel full --run "$rscript" > "$slog" 2>&1
        rc=$?
        rm -f "$canary"
        trap - EXIT INT TERM
        [ "$rc" -eq 0 ] && write_result "$name" PASS || fail_from_session "$name" "$rc" "$cdir" "$slog"
        return
    fi

    if [ "$name" = "nothing-left" ]; then
        cat > "$rscript" <<'EOF'
: > "$BENCH_DIR/.alive"
for i in $(seq 1 100); do
    [ -f "$BENCH_DIR/.pos_done" ] && exit 0
    sleep 0.1
done
echo "timeout waiting for host positive control" > "$BENCH_DIR/case-error.txt"
exit 1
EOF
        "$SESSION_SH" --out "$cdir" --layout single --panel full --run "$rscript" > "$slog" 2>&1 &
        local spid=$!
        local abs_cdir="" pos="" i
        for i in $(seq 1 400); do
            [ -f "$cdir/.alive" ] && break
            kill -0 "$spid" 2>/dev/null || break
            sleep 0.2
        done
        if [ -f "$cdir/.alive" ]; then
            abs_cdir="$(cd "$cdir" && pwd)"
            pos="$(scan_bench_env "$abs_cdir")"
            : > "$cdir/.pos_done"
        fi
        wait "$spid"
        rc=$?
        [ "$rc" -eq 0 ] || { fail_from_session "$name" "$rc" "$cdir" "$slog"; return; }
        case " $pos " in
            *:plasmashell\ *) ;;
            *) write_result "$name" FAIL "positive control missed plasmashell (found: '$pos')"; return ;;
        esac
        case " $pos " in
            *:kwin_wayland\ *) ;;
            *) write_result "$name" FAIL "positive control missed kwin_wayland (found: '$pos')"; return ;;
        esac
        local leaked
        leaked="$(scan_bench_env "$abs_cdir")"
        [ -z "$leaked" ] || { write_result "$name" FAIL "processes still hold ISLAND_BENCH_DIR=$abs_cdir: $leaked"; return; }
        local lp
        for lp in $LIVE_SHELL_PIDS; do
            kill -0 "$lp" 2>/dev/null || { write_result "$name" FAIL "live plasmashell pid $lp disappeared"; return; }
        done
        write_result "$name" PASS
        return
    fi

    local spec header body layout panel expected_opens
    spec="$(case_spec "$name")" || { write_result "$name" FAIL "unknown case '$name'"; return; }
    header="$(printf '%s\n' "$spec" | head -n 1)"
    body="$(printf '%s\n' "$spec" | tail -n +2)"
    IFS='|' read -r layout panel expected_opens <<< "$header"

    { printf '%s\n' "$RUN_HELPERS"; printf '%s\n' "$body"; } > "$rscript"
    "$SESSION_SH" --out "$cdir" --layout "$layout" --panel "$panel" --driver "$DRIVER_QML" --run "$rscript" > "$slog" 2>&1
    rc=$?
    [ "$rc" -eq 0 ] || { fail_from_session "$name" "$rc" "$cdir" "$slog"; return; }
    reason="$(python3 "$JUDGE_PY" "$cdir" "$expected_opens")" && write_result "$name" PASS || write_result "$name" FAIL "$reason"
}

MAX_JOBS=4
ACTIVE_PIDS=()
reap_one() {
    local remaining=() p
    for p in "${ACTIVE_PIDS[@]}"; do
        if kill -0 "$p" 2>/dev/null; then
            remaining+=("$p")
        else
            wait "$p" || true
        fi
    done
    ACTIVE_PIDS=("${remaining[@]}")
}

for c in "${CASES[@]}"; do
    while [ "${#ACTIVE_PIDS[@]}" -ge "$MAX_JOBS" ]; do
        sleep 0.2
        reap_one
    done
    run_case "$c" &
    ACTIVE_PIDS+=("$!")
done
for p in "${ACTIVE_PIDS[@]}"; do
    wait "$p" || true
done

FAILS=0
for c in "${CASES[@]}"; do
    res_file="$OUT_BASE/.res-${c}"
    if [ -f "$res_file" ]; then
        line="$(cat "$res_file")"
        printf '%s\n' "$line"
        case "$line" in PASS\ *) ;; *) FAILS=$((FAILS + 1)) ;; esac
    else
        printf 'FAIL %s: missing result\n' "$c"
        FAILS=$((FAILS + 1))
    fi
done
echo "Logs: $OUT_BASE" >&2
exit "$FAILS"
