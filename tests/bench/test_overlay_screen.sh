#!/usr/bin/env bash
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
SESSION_SH="$SCRIPT_DIR/session.sh"
DRIVER_QML="$SCRIPT_DIR/drivers/open_overlay.qml"
JUDGE_PY="$SCRIPT_DIR/judge_opens.py"

ALL_CASES=()
for w in notifications visualintelligence dock; do
    for s in lower upper swapped right shortcut; do
        ALL_CASES+=("${w}-${s}")
    done
done

CASES=("$@")
[ "${#CASES[@]}" -gt 0 ] || CASES=("${ALL_CASES[@]}")

reject_duplicate_cases "${CASES[@]}"
resolve_bench_out overlay-bench

case_spec() {
    local name="$1"
    local widget="${name%%-*}"
    local scenario="${name#*-}"
    case "$widget" in
        notifications|visualintelligence|dock) ;;
        *) return 1 ;;
    esac
    case "$scenario" in
        lower)
            echo "${widget}|stacked|Virtual-0|open|2"
            ;;
        upper)
            echo "${widget}|stacked|Virtual-1|open|2"
            ;;
        swapped)
            echo "${widget}|swapped|Virtual-1|open|2"
            ;;
        right)
            echo "${widget}|side|Virtual-0|open|2"
            ;;
        shortcut)
            echo "${widget}|stacked|Virtual-0|shortcut|3"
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
    local spec widget layout target second_action expected_opens rc=0 reason="" note=""

    spec="$(case_spec "$name")" || { write_result "$name" FAIL "unknown case '$name'"; return; }
    IFS='|' read -r widget layout target second_action expected_opens <<< "$spec"

    {
        printf '%s\n' "$RUN_HELPERS"
        cat <<EOF
wait_ready "$target" 1 30 || exit 1
wait_open_and_layer9 "$target" 1 15 open || exit 1
wait_close_removed "$target" "\$LAST_OPENED_ID" 10 || exit 1
EOF
        if [ "$second_action" = "shortcut" ]; then
            # Click on the other screen first, so that a shortcut stuck to the first one is caught.
            cat <<'EOF'
wait_ready Virtual-1 1 30 || exit 1
wait_open_and_layer9 Virtual-1 2 15 open || exit 1
wait_close_removed Virtual-1 "$LAST_OPENED_ID" 10 || exit 1
wait_open_and_layer9 Virtual-0 3 15 shortcut || exit 1
EOF
        else
            echo "wait_open_and_layer9 \"$target\" 2 15 open || exit 1"
        fi
        echo 'log_event "CLOSE end"'
    } > "$rscript"

    "$SESSION_SH" --widget "$widget" --out "$cdir" --layout "$layout" --panel full --driver "$DRIVER_QML" --run "$rscript" > "$slog" 2>&1
    rc=$?
    [ "$rc" -eq 0 ] || { fail_from_session "$name" "$rc" "$cdir" "$slog"; return; }
    if reason="$(python3 "$JUDGE_PY" --overlay "$cdir" "$expected_opens")"; then
        if [ "$second_action" = "shortcut" ]; then
            note="$(printf '%s\n' "$reason" | grep -oE 'shortcut_output=[^ );]+' | tail -n 1 || true)"
        fi
        write_result "$name" PASS "$note"
    else
        write_result "$name" FAIL "$reason"
    fi
}

run_cases_parallel run_case "${CASES[@]}"
exit $?
