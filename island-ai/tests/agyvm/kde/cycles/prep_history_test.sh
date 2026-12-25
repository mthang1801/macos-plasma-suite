#!/usr/bin/env bash
# prep-cycles with and without --history, no VM and no broker build. Without the
# switch every file and line must be what BASE (default d75d632) makes.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
repo=$(realpath "$here/../../../../..")
# Its Island is patched as today's is: the layer rule of IslandMorphWindow.qml
# came with it.
base="${BASE:-d75d632}"
qml="$repo/island-ai/ui"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/prep-history.XXXXXXXX")
trap 'rm -r -- "$tmp"' EXIT

failures=0
fail() {
    echo "FAIL $*" >&2
    failures=$((failures + 1))
}

kde=island-ai/tests/agyvm/kde
old="$tmp/repo/$kde"
mkdir -p "$tmp/repo"
ln -s "$repo/plasmoids" "$repo/shared" "$repo/scripts" "$tmp/repo/"
# Where a file of today was before the tab moved to island-ai/ui. One with no
# entry was not there at all.
declare -A before=([island-ai/ui/overlay-ui.sh]=$kde/overlay-ui.sh)
for f in "$kde"/{cycles/prep-cycles,cycles/guest-cycles,cycles/qa-cycles,media/make-samples.sh} \
    island-ai/ui/{overlay-ui,copy}.sh; do
    path=$f
    git -C "$repo" cat-file -e "$base:$path" 2>/dev/null || path=${before[$f]:-}
    [[ -n $path ]] || continue
    mkdir -p "$tmp/repo/${path%/*}"
    git -C "$repo" show "$base:$path" >"$tmp/repo/$path"
    chmod +x "$tmp/repo/$path"
done

# $1 script folder, $2 name of the result, rest the arguments. Both runs use the
# same work path, which the output names.
prep() {
    local from=$1 name=$2
    shift 2
    CYCLES=7 "$from/prep-cycles" --work "$tmp/w" --qml-dir "$qml" --skip-broker "$@" \
        >"$tmp/$name.out" 2>&1 || { fail "$name: prep-cycles failed: $(cat "$tmp/$name.out")"; return 1; }
    mv "$tmp/w" "$tmp/$name"
}

for view in morph popup; do
    for mode in plain attach; do
        args=()
        [[ $mode == attach ]] && args=(--attach)
        prep "$old/cycles" "head-$mode-$view" "${args[@]}" "$view" || continue
        prep "$here" "now-$mode-$view" "${args[@]}" "$view" || continue
        # The media samples carry the time they were made.
        diff -r -x samples "$tmp/head-$mode-$view" "$tmp/now-$mode-$view" >"$tmp/diff" \
            || fail "$mode $view: files differ from $base: $(head -c 600 "$tmp/diff")"
        diff "$tmp/head-$mode-$view.out" "$tmp/now-$mode-$view.out" >"$tmp/diff" \
            || fail "$mode $view: output differs from $base: $(cat "$tmp/diff")"
    done
done

# $1 file, $2 fixed text, $3 how often it must be there
has() {
    local n
    n=$(grep -cF -- "$2" "$1" || :)
    [[ $n == "$3" ]] || fail "${1#"$tmp"/}: '$2' is there $n times, want $3"
}

for view in morph popup; do
    prep "$here" "history-$view" --history "$view" || continue
    out="$tmp/history-$view"
    ui="$out/overlay/fixture/plasmoids/island/contents/ui"
    has "$tmp/history-$view.out" "PREPARED view=$view attach=0 cycles=7" 1
    has "$tmp/history-$view.out" "history=1" 1
    has "$ui/main.qml" 'function qaHistoryTick()' 1
    has "$ui/main.qml" '} else if (root.qaStage === "history") {' 1
    has "$ui/main.qml" 'root.qaStage = "history"' 1
    has "$ui/main.qml" 'root.qaStage = "wait_stream"' 0
    has "$ui/main.qml" 'readonly property int qaTotalCycles: 7' 1
    # No agent turn: the self test of the tab stays off.
    has "$ui/TrialChat.qml" 'readonly property bool smoke: false' 1
    has "$ui/TrialChat.qml" 'objectName: "qaTranscript"' 1
    for guest in "$out/guest" "$out/overlay/fixture/guest"; do
        has "$guest" '. /run/island/guest-history' 1
        has "$guest" '*QA_HISTORY*|' 1
        bash -n "$guest" || fail "$view: the guest script does not parse"
        # Filled before the panel is there, so before the baseline.
        [[ $(grep -nF '. /run/island/guest-history' "$guest" | cut -d: -f1) -lt $(grep -nF 'new Panel(' "$guest" | cut -d: -f1) ]] \
            || fail "$view: the history is filled after the panel"
    done
    has "$out/overlay/fixture/guest-history" 'echo HISTORY_MODE' 1
    has "$out/overlay/fixture/guest-history" 'TestSeedGuestHistory' 1
    cmp -s "$out/guest" "$out/overlay/fixture/guest" || fail "$view: the two guest scripts differ"
done

# A run without the switch in the same folder leaves nothing of it behind.
if [[ -d "$tmp/history-morph" ]]; then
    mv "$tmp/history-morph" "$tmp/w"
    prep "$here" again morph && diff -r "$tmp/now-plain-morph" "$tmp/again" >"$tmp/diff" \
        || fail "a plain run after --history differs: $(head -c 600 "$tmp/diff")"
fi

# Not together with --attach.
rc=0
"$here/prep-cycles" --work "$tmp/both" --skip-broker --history --attach morph >"$tmp/both.out" 2>&1 || rc=$?
[[ $rc == 2 ]] || fail "--history --attach: exit $rc, want 2"
grep -qF -- '--history and --attach exclude each other' "$tmp/both.out" || fail "--history --attach: $(cat "$tmp/both.out")"
[[ ! -e "$tmp/both" ]] || fail "--history --attach wrote files"

# A --qml-dir with no list stops before anything staged is touched.
kept="$tmp/kept/overlay/fixture/plasmoids/island"
mkdir -p "$tmp/nolist" "$kept"
cp "$qml"/{TrialChat.qml,AgentPanel.qml,AiDraft.js} "$tmp/nolist/"
touch "$kept/staged"
rc=0
"$here/prep-cycles" --work "$tmp/kept" --qml-dir "$tmp/nolist" --skip-broker morph >"$tmp/nolist.out" 2>&1 || rc=$?
[[ $rc == 1 ]] || fail "--qml-dir without files.txt: exit $rc, want 1"
grep -qF "missing files.txt in $tmp/nolist" "$tmp/nolist.out" || fail "--qml-dir without files.txt: $(cat "$tmp/nolist.out")"
[[ -e $kept/staged ]] || fail "--qml-dir without files.txt: the staged files are gone"

if ((failures)); then
    echo "prep_history_test: $failures failure(s)" >&2
    exit 1
fi
echo "prep_history_test: plain and --attach runs are those of $base; --history adds its stage to both views"
