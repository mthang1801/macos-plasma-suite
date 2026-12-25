#!/usr/bin/env bash
# files_test.sh: files.txt names the files that make the tab, and copy.sh copies
# exactly those.
set -euo pipefail
shopt -s extglob
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/files-test.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT

failures=0
fail() {
    echo "FAIL $*" >&2
    failures=$((failures + 1))
}

# Only the tests use these. Every other .qml and .js of the folder is the tab's.
test_only() { [[ $1 == @(DrawingCheck.qml|drawing.js|codeBlock.js|tst_*) ]]; }

mapfile -t listed <"$here/files.txt"
declare -A in_list=()
for f in "${listed[@]}"; do
    [[ $f == +([A-Za-z0-9_]).@(qml|js) ]] || { fail "not a file name of the tab: '$f'"; continue; }
    [[ -z ${in_list[$f]:-} ]] || fail "listed twice: $f"
    in_list[$f]=1
    [[ -f $here/$f ]] || fail "listed, but not there: $f"
    ! test_only "$f" || fail "only for the tests, but listed: $f"
done
for f in TrialChat.qml AgentPanel.qml; do
    [[ -f $here/$f ]] || fail "not there: $f"
done
for f in "$here"/*.{qml,js}; do
    f=${f##*/}
    test_only "$f" || [[ -n ${in_list[$f]:-} ]] || fail "not listed: $f"
done

mkdir "$work/all"
if "$here/copy.sh" "$work/all"; then
    diff <(printf '%s\n' "${listed[@]}" | sort) <(ls -A "$work/all" | sort) >&2 || fail "copy.sh: not the listed files"
    for f in "${listed[@]}"; do
        cmp -s "$here/$f" "$work/all/$f" || fail "copy.sh: $f differs"
    done
else
    fail "copy.sh failed"
fi

# Another folder of the tab brings its own list. One file short, nothing is copied.
mkdir "$work/from" "$work/own" "$work/short"
touch "$work/from/A.qml" "$work/from/B.qml"
echo A.qml >"$work/from/files.txt"
"$here/copy.sh" "$work/own" "$work/from" && [[ $(ls -A "$work/own") == A.qml ]] || fail "copy.sh: the list of another folder"
printf 'A.qml\nC.qml\n' >"$work/from/files.txt"
if message=$("$here/copy.sh" "$work/short" "$work/from" 2>&1); then
    fail "copy.sh: went on without a listed file"
fi
[[ ${message:-} == *C.qml* && -z $(ls -A "$work/short") ]] || fail "copy.sh: without a listed file: ${message:-}"

: >"$work/from/files.txt"
if message=$("$here/copy.sh" "$work/short" "$work/from" 2>&1); then
    fail "copy.sh: went on with an empty list"
fi
[[ ${message:-} == *'empty files.txt'* ]] || fail "copy.sh: with an empty list: ${message:-}"

if ((failures)); then
    echo "files_test: $failures failure(s)" >&2
    exit 1
fi
echo "files_test: ${#listed[@]} files of the tab, listed and copied"
