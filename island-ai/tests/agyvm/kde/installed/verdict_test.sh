#!/usr/bin/env bash
# verdict.sh on made-up result lines: every expected step exactly once.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
top=$(mktemp -d "${TMPDIR:-/var/tmp}/island-verdict.XXXXXXXX")
trap 'rm -r -- "$top"' EXIT
printf '%s\n' '# group stage step' 'g 1 install' 'g 1 one' 'g 2 two.5' 'h 1 install' >"$top/list"
failed=0
check() { # name, exit code, last line, lines; then the steps asked for
    local name=$1 code=$2 last=$3 got=0 out
    printf 'ISLAND_PRODUCT commit=%040d dirty=1 sha256=%064d\n%b' 1 2 "$4" >"$top/lines"
    last+=" (not final evidence: uncommitted changes)"
    shift 4
    out=$("$here/verdict.sh" "$top/list" "$top/lines" g "$@") || got=$?
    if [[ $got != "$code" || ${out##*$'\n'} != "$last" ]]; then
        printf 'FAIL %s: exit %s\n%s\n' "$name" "$got" "$out"
        failed=1
    fi
}
ok() { echo "ISLAND_STEP g.$1 PASS n=- why=-\n"; }
all=$(ok install)$(ok one)$(ok two.5)
check all-pass 0 'ISLAND_VERDICT PASS group=g steps=3 passed=3 failed=0 missing=0' "ISLAND_NOTE x\n${all}ISLAND_END\n"
check one-fails 1 'ISLAND_VERDICT FAIL group=g steps=3 passed=2 failed=1 missing=0' "$(ok install)$(ok one)ISLAND_STEP g.two.5 FAIL n=4 why=left:x\n"
check one-missing 1 'ISLAND_VERDICT FAIL group=g steps=3 passed=2 failed=0 missing=1' "$(ok install)$(ok one)"
check nothing 1 'ISLAND_VERDICT FAIL group=g steps=3 passed=0 failed=0 missing=3' ''
check twice 1 'ISLAND_VERDICT FAIL group=g steps=3 passed=2 failed=1 missing=0' "$all$(ok one)"
check not-listed 1 'ISLAND_VERDICT FAIL group=g steps=3 passed=3 failed=0 missing=0' "$all$(ok other)"
check other-group 1 'ISLAND_VERDICT FAIL group=g steps=3 passed=3 failed=0 missing=0' "${all}ISLAND_STEP h.install PASS n=- why=-\n"
check malformed 1 'ISLAND_VERDICT FAIL group=g steps=3 passed=3 failed=0 missing=0' "${all}ISLAND_STEP g.one PASS\n"
check chosen 0 'ISLAND_VERDICT PASS group=g steps=2 passed=2 failed=0 missing=0' "$(ok install)$(ok two.5)" two.5
check chosen-but-more 1 'ISLAND_VERDICT FAIL group=g steps=2 passed=2 failed=0 missing=0' "$all" two.5
((failed)) && exit 1
echo "verdict: ok"
