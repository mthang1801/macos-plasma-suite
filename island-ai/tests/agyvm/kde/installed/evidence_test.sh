#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")" || exit 1
# shellcheck source=pack.sh
. ./pack.sh
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-product.XXXXXXXX") || exit 1
trap 'rm -r -- "$work"' EXIT
failed=0
bad() { echo "FAIL $1"; failed=1; }
printf '%s\n' 'life 1 install' 'life 1 first-start' 'life 1 qml-errors' >"$work/list"
lines=$work/lines
printf 'ISLAND_STEP life.%s PASS n=0 why=-\n' install first-start >"$lines"
judge() { ./verdict.sh "$work/list" "$lines" life first-start >"$work/verdict"; }
judge && bad unchecked
echo 'ISLAND_STEP life.qml-errors PASS n=0 why=-' >>"$lines"
judge && bad unidentified
./verdict.sh "$work/list" "$lines" life >"$work/verdict" && bad missing-product
mkdir -p "$work/tree/fixture/repo/scripts"
script=$work/tree/fixture/repo/scripts/setup-island-ai.sh
echo first >"$script"
hash=$(fixture_hash "$work/tree")
echo second >"$script"
[[ $(fixture_hash "$work/tree") != "$hash" ]] || bad setup-not-hashed
echo first >"$script"
[[ $(fixture_hash "$work/tree") == "$hash" ]] || bad unstable
product="ISLAND_PRODUCT commit=$(printf '%040d' 7) dirty=1 sha256=$hash"
echo "$product" >>"$lines"
judge && grep -Fxq "$product" "$work/verdict" || bad identity
tail -1 "$work/verdict" | grep -Fq 'not final evidence: uncommitted changes' || bad dirty
ISLAND_FINAL=1 judge && bad final-dirty
printf '%s\n' 'ISLAND_NOTE numbers.cycles: slope 7' 'ISLAND_NOTE qml-errors WaylandClipboard stop count=1' >>"$lines"
judge && [[ $(grep -c '^ISLAND_NOTE ' "$work/verdict") == 2 ]] || bad notes
echo "$product" >>"$lines"
judge && bad duplicate
echo "$product" >"$work/a"
echo "${product/dirty=1/dirty=0}" >"$work/b"
if ! declare -F same_product >/dev/null || ! same_product "$work/a" "$work/a" || same_product "$work/a" "$work/b"; then
    bad mixed
fi
groups=(numbers broken desktop setup life slow)
files=()
for group in "${groups[@]}"; do
    files+=("$work/$group")
    echo "${product/dirty=1/dirty=0}" >"$work/$group"
    awk -v g="$group" '$1==g {print "ISLAND_STEP "g"."$3" PASS n=0 why=-"}' steps.list >>"$work/$group"
done
compare() { ./verdict.sh --compare "$@" >"$work/summary" 2>&1; }
compare "${files[@]}" && tail -1 "$work/summary" | grep -q 'ISLAND_VERDICT PASS' || bad complete
compare "${files[@]:0:5}" && bad missing
compare "${files[@]:0:5}" "$work/life" && bad repeated
for edit in 's/dirty=0/dirty=1/' 's/commit=0/commit=a/'  "s/sha256=$hash/sha256=$(printf '%064d' 0)/" 's/PASS/FAIL/' '/release-30min/d'; do
    sed "$edit" "$work/slow" >"$work/altered"
    compare "${files[@]:0:5}" "$work/altered" && bad "$edit"
    if [[ $edit == *dirty* ]]; then
        tail -1 "$work/summary" | grep -Fq 'not final evidence: uncommitted changes' || bad comparison-warning
    fi
done
((failed)) || echo "evidence: ok"
exit "$failed"
