#!/usr/bin/env bash
# copy.sh DEST [FROM]: copies the files of the tab, as FROM/files.txt names them,
# into DEST. FROM is this folder unless given. Nothing is copied if one is missing.
set -euo pipefail
[[ ($# == 1 || $# == 2) && -d $1 ]] || { echo "usage: $0 DEST [FROM]" >&2; exit 2; }
from=${2:-$(cd "$(dirname "$0")" && pwd)}
[[ -f $from/files.txt ]] || { echo "missing files.txt in $from" >&2; exit 1; }
mapfile -t files <"$from/files.txt"
((${#files[@]})) || { echo "empty files.txt in $from" >&2; exit 1; }
for f in "${files[@]}"; do
    [[ -f $from/$f ]] || { echo "missing $f in $from" >&2; exit 1; }
done
for f in "${files[@]}"; do
    cp -- "$from/$f" "$1/"
done
