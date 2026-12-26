#!/usr/bin/env bash
# verdict.sh LIST LINES GROUP [STEP...]: judges the result lines of a run. Every
# step of the group in LIST (or those named plus "install" and "qml-errors") has to be there once,
# as "ISLAND_STEP group.step PASS|FAIL n=N why=WORD", and no other step.
set -euo pipefail

compare_runs() {
    local here file group seen=" " failed=0 warning=
    here=$(cd "$(dirname "$0")" && pwd)
    # shellcheck source=pack.sh
    . "$here/pack.sh"
    if (($# != 6)); then echo "ISLAND_VERDICT FAIL need six groups"; return 1; fi
    for file in "$@"; do
        group=$(awk '$1=="ISLAND_STEP" {split($2,a,"[.]"); print a[1]; exit}' "$file") || group=
        case $group in
            life|desktop|setup|broken|numbers|slow) ;;
            *) echo "ISLAND_INVALID group in $file"; failed=1; continue ;;
        esac
        if [[ $seen == *" $group "* ]]; then echo "ISLAND_TWICE $group"; failed=1; fi
        seen+="$group "
        ISLAND_FINAL=1 "$here/verdict.sh" "$here/steps.list" "$file" "$group" || failed=1
    done
    same_product "$@" || { echo "ISLAND_INVALID different products"; failed=1; }
    if ((failed)); then
        if grep -q '^ISLAND_PRODUCT .* dirty=1 ' -- "$@"; then
            warning=" (not final evidence: uncommitted changes)"
        fi
        echo "ISLAND_VERDICT FAIL comparison$warning"
        return 1
    fi
    echo "ISLAND_VERDICT PASS groups=6"
}

if [[ ${1:-} == --compare ]]; then
    shift
    compare_runs "$@"
    exit
fi
(($# >= 3)) || { echo "usage: $0 LIST LINES GROUP [STEP...]" >&2; exit 2; }
list=$1 lines=$2 group=$3
shift 3

awk -v final="${ISLAND_FINAL:-0}" -v group="$group" -v chosen=" $* " '
NR == FNR {
    if ($1 == group && (chosen == "  " || $3 == "install" || $3 == "qml-errors" || index(chosen, " " $3 " "))) {
        name = group "." $3
        if (!(name in expected)) order[++steps] = name
        expected[name] = 1
    }
    next
}
$1 == "ISLAND_NOTE" && $2 ~ /^(numbers[.]|qml-errors$)/ {print; next}
$1 == "ISLAND_PRODUCT" {
    if ($3 == "dirty=1") {
        warning=" (not final evidence: uncommitted changes)"
        if (final == 1) bad=1
    }
    products++
    if ($0 !~ /^ISLAND_PRODUCT commit=[a-f0-9]{40}([a-f0-9]{24})? dirty=[01] sha256=[a-f0-9]{64}$/) bad=1
    print
    next
}
$1 == "ISLAND_STEP" {
    if (!($2 in expected)) { print "ISLAND_UNEXPECTED " $0; bad = 1; next }
    if ($0 !~ /^ISLAND_STEP [^ ]+ (PASS|FAIL) n=[^ ]+ why=[^ ]+$/) { print "ISLAND_UNREADABLE " $0; bad = 1; next }
    seen[$2]++
    if ($3 == "FAIL") fails[$2] = 1
}
END {
    for (i = 1; i <= steps; i++) {
        name = order[i]
        if (!seen[name]) { print "ISLAND_MISSING " name; missing++ }
        else if (fails[name]) { print "ISLAND_FAILED " name; failed++ }
        else if (seen[name] > 1) { print "ISLAND_TWICE " name; failed++ }
        else passed++
    }
    if (products != 1) { print "ISLAND_INVALID product"; bad=1 }
    word = (bad || failed || missing || !steps) ? "FAIL" : "PASS"
    printf "ISLAND_VERDICT %s group=%s steps=%d passed=%d failed=%d missing=%d%s\n", word, group, steps, passed, failed, missing, warning
    exit word == "PASS" ? 0 : 1
}
' "$list" <(tr -d '\r' <"$lines")
