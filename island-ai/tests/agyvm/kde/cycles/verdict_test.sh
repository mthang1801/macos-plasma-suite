#!/usr/bin/env bash
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
verdict_bin="$here/cycles-verdict"
data_dir="$here/testdata"

failures=0

check_fixture() {
    local name=$1
    local expect_verdict=$2
    local expect_warn=$3
    local expect_metric=$4
    local expect_note=$5
    local cycles_override=${6:-}
    shift 5
    if [[ $# -gt 0 ]]; then shift; fi
    local file="$data_dir/$name"
    local cycles out rc actual_verdict actual_warn actual_metric actual_note

    if [[ ! -r "$file" ]]; then
        echo "MISMATCH $name: missing fixture $file" >&2
        failures=$((failures + 1))
        return
    fi

    if [[ -n "$cycles_override" ]]; then
        cycles="$cycles_override"
    else
        cycles=$(awk '($1 == "PSS_CYCLE" || $1 == "SMAPS") && $2 ~ /^[0-9]+$/ { if ($2 + 0 > m) m = $2 + 0 } END { print m + 0 }' "$file")
    fi
    if [[ $cycles -lt 3 ]]; then
        echo "MISMATCH $name: could not determine CYCLES from fixture (got $cycles)" >&2
        failures=$((failures + 1))
        return
    fi

    set +e
    out=$(CYCLES="$cycles" "$verdict_bin" "$file" 2>&1)
    rc=$?
    set -e

    actual_verdict=$(printf '%s\n' "$out" | grep -m1 '^verdict=' || true)
    actual_warn=$(printf '%s\n' "$out" | grep -m1 '^WARN_LEVEL=' || true)
    actual_metric=$(printf '%s\n' "$out" | grep -m1 '^verdict_metric=' || true)
    actual_note=$(printf '%s\n' "$out" | grep -m1 '^metric_note=' || true)

    local ok=1
    if [[ "$actual_verdict" != "$expect_verdict" ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): verdict got=[$actual_verdict] want=[$expect_verdict]"
        ok=0
    fi
    if [[ "$actual_warn" != "$expect_warn" ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): WARN_LEVEL got=[$actual_warn] want=[$expect_warn]"
        ok=0
    fi
    if [[ "$actual_metric" != "$expect_metric" ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): metric got=[$actual_metric] want=[$expect_metric]"
        ok=0
    fi
    if [[ "$expect_note" == present && -z "$actual_note" ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): metric_note missing"
        ok=0
    elif [[ "$expect_note" == absent && -n "$actual_note" ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): metric_note unexpected=[$actual_note]"
        ok=0
    elif [[ "$expect_note" == metric_note=* && "$actual_note" != "$expect_note" ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): metric_note got=[$actual_note] want=[$expect_note]"
        ok=0
    fi
    if [[ "$expect_verdict" == "verdict=PASS" && $rc -ne 0 ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): exit code got=$rc want=0"
        ok=0
    elif [[ "$expect_verdict" == verdict=FAIL* && $rc -eq 0 ]]; then
        echo "MISMATCH $name (CYCLES=$cycles): exit code got=0 want!=0"
        ok=0
    fi

    local spec line
    for spec in "$@"; do
        if [[ "$spec" == exact:* ]]; then
            line="${spec#exact:}"
            if ! printf '%s\n' "$out" | grep -Fxq -- "$line"; then
                echo "MISMATCH $name (CYCLES=$cycles): expected line missing=[$line]"
                ok=0
            fi
        elif [[ "$spec" == absent:* ]]; then
            line="${spec#absent:}"
            if printf '%s\n' "$out" | grep -Fq -- "$line"; then
                echo "MISMATCH $name (CYCLES=$cycles): unexpected match=[$line]"
                ok=0
            fi
        fi
    done

    if ((ok)); then
        echo "OK $name (CYCLES=$cycles) $actual_verdict${actual_warn:+ $actual_warn}"
    else
        failures=$((failures + 1))
    fi
}

check_fixture "leak.status" \
    "verdict=FAIL (slope_20_40_exceeds_128 slope_31_40_exceeds_128 closed_slope_20_40_exceeds_128 closed_slope_31_40_exceeds_128)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "plateau-high.status" \
    "verdict=PASS" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "plateau-over-warn.status" \
    "verdict=PASS" \
    "WARN_LEVEL=over_20480" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "late-leak.status" \
    "verdict=FAIL (slope_20_40_exceeds_128 slope_31_40_exceeds_128 closed_slope_20_40_exceeds_128 closed_slope_31_40_exceeds_128)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "pollers.status" \
    "verdict=FAIL (pollers_running_at_closed)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "legacy-pss.status" \
    "verdict=PASS" \
    "" \
    "verdict_metric=Pss" \
    "metric_note=fallback to PSS (no SMAPS lines in log; shared-library PSS shifts when other processes start/stop)"

check_fixture "noisy-flat.status" \
    "verdict=PASS" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:verdict_slope_window=20..40" \
    "exact:verdict_last10_window=31..40"

check_fixture "step-c25.status" \
    "verdict=FAIL (slope_20_40_exceeds_128 closed_slope_20_40_exceeds_128)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:slope_20_40_kib_per_cycle=265.97" \
    "exact:slope_31_40_kib_per_cycle=0.00"

check_fixture "late-only-leak.status" \
    "verdict=FAIL (slope_31_40_exceeds_128 closed_slope_31_40_exceeds_128)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:slope_20_40_kib_per_cycle=100.00" \
    "exact:slope_31_40_kib_per_cycle=200.00"

check_fixture "missing-cycle-line.status" \
    "verdict=FAIL (missing_closed)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:closed_missing=7"

check_fixture "partial-smaps.status" \
    "verdict=FAIL (missing_released missing_closed)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:released_missing=7,8,9,10,11,12" \
    "exact:closed_missing=7,8,9,10,11,12"

check_fixture "smaps-closed-only.status" \
    "verdict=FAIL (missing_base missing_released)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "anon-fallback.status" \
    "verdict=PASS" \
    "" \
    "verdict_metric=Anonymous" \
    "metric_note=fallback to Anonymous (SMAPS lines had no PrivDirty)"

check_fixture "smaps-pss-only.status" \
    "verdict=PASS" \
    "" \
    "verdict_metric=Pss" \
    "metric_note=fallback to PSS (SMAPS lines had no PrivDirty or Anonymous; shared-library PSS shifts when other processes start/stop)"

# A locked or blanked session does not show the panel, so its numbers prove nothing.
check_fixture "session-locked.status" \
    "verdict=FAIL (session_locked)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:session_locked_cycles=20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40"

check_fixture "display-off.status" \
    "verdict=FAIL (display_off)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:display_off_cycles=30,31,32,33,34,35,36,37,38,39,40"

check_fixture "missing-session.status" \
    "verdict=FAIL (missing_session)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:session_missing=12"

# With --attach every cycle must attach, record, open each popup and leave no staged file.
check_fixture "attach-ok.status" \
    "verdict=PASS" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "attach-left.status" \
    "verdict=FAIL (staging_not_empty)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:staging_left_cycles=9"

check_fixture "attach-unchecked.status" \
    "verdict=FAIL (attach_incomplete missing_staging)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:attach_incomplete_cycles=5" \
    "exact:staging_missing=7"

# With --history every cycle must list all 200, open the row menu and show a conversation.
check_fixture "history-ok.status" \
    "verdict=PASS" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "history-incomplete.status" \
    "verdict=FAIL (history_incomplete)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:history_incomplete_cycles=3,5,7,8,9,11"

# A damaged serial line can lose HISTORY_MODE: the cycle lines say it too.
check_fixture "history-unmarked.status" \
    "verdict=FAIL (history_incomplete)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "" \
    "exact:history_incomplete_cycles=3,5,7,8,9,11"

# Window fallback boundaries (N<10, N<12, 12<=N<20, N=20).
check_fixture "plateau-over-warn.status" \
    "verdict=PASS" \
    "WARN_LEVEL=over_20480" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "6" \
    "exact:verdict_slope_window=2..6" \
    "exact:slope_limit_kib_per_cycle=256" \
    "absent:verdict_last10_window="

check_fixture "plateau-over-warn.status" \
    "verdict=PASS" \
    "WARN_LEVEL=over_20480" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "11" \
    "exact:verdict_slope_window=2..11" \
    "exact:slope_limit_kib_per_cycle=128" \
    "absent:verdict_last10_window="

check_fixture "plateau-over-warn.status" \
    "verdict=PASS" \
    "WARN_LEVEL=over_20480" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "15" \
    "exact:verdict_slope_window=2..15" \
    "exact:verdict_last10_window=6..15" \
    "exact:slope_limit_kib_per_cycle=128"

check_fixture "plateau-over-warn.status" \
    "verdict=PASS" \
    "WARN_LEVEL=over_20480" \
    "verdict_metric=Private_Dirty" \
    "absent" \
    "20" \
    "exact:verdict_slope_window=10..20" \
    "exact:verdict_last10_window=11..20" \
    "exact:slope_limit_kib_per_cycle=128"

check_fixture "qa-timeout.status" \
    "verdict=FAIL (panel_timeout)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "type-error.status" \
    "verdict=FAIL (script_error)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "reference-error.status" \
    "verdict=FAIL (script_error)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "broker-fail.status" \
    "verdict=FAIL (broker_test_failed)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

check_fixture "finished-fail.status" \
    "verdict=FAIL (run_failed)" \
    "" \
    "verdict_metric=Private_Dirty" \
    "absent"

if ((failures > 0)); then
    echo "VERDICT_TEST FAIL ($failures mismatch(es))"
    exit 1
fi
echo "VERDICT_TEST PASS"
