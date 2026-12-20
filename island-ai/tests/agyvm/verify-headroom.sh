#!/usr/bin/env bash
# P0.5I. Default to replay. --run boots offline guests one at a time.
set -euo pipefail
cd -- "$(dirname -- "$0")"
export LC_ALL=C
dir=fixtures
if [[ $# == 1 && $1 == --run ]]; then
    dir=$(mktemp -d)
    trap 'rm -r -- "$dir"' EXIT
elif (( $# )); then
    exit 2
fi
# Repeat in reverse order to separate boot order from guest size.
for name in hold-low hold load-low load pressure-ram pressure-parent hold-2 hold-low-2; do
    mode=${name%-2}
    trace="$dir/i-$name.trace"
    if [[ $dir != fixtures ]]; then
        result=0
        ./run.sh "--$mode" >"$trace" || result=$?
        if [[ $mode == pressure-* ]]; then
            [[ $result == 1 ]] || { echo "unexpected $mode exit $result" >&2; exit 1; }
        else
            [[ $result == 0 ]] || { echo "$mode failed" >&2; exit 1; }
        fi
    fi
    gawk -v profile="$mode" -f summary.awk "$trace"
done
