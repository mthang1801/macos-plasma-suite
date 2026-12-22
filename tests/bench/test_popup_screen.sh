#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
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

reject_duplicate_cases "${CASES[@]}"
resolve_bench_out island-bench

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

run_cases_parallel run_case "${CASES[@]}"
exit $?
