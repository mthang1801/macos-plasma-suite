#!/usr/bin/env bash
# Compare independent boots. Never aggregate a rejected trace.
set -euo pipefail
export LC_ALL=C
[[ $# == 2 ]] || { echo "Usage: $0 reference.trace variant.trace" >&2; exit 2; }
here=$(cd -- "$(dirname -- "$0")" && pwd)
for trace in "$@"; do
    gawk -f "$here/report.awk" -- "$trace" >/dev/null
done
gawk -- '
$1 == "ISLAND_VM" { vm[ARGIND]=$0 }
$1 == "ISLAND_TRIAL" { first[ARGIND]=$2; variant[ARGIND]=$3; version[ARGIND]=$4 }
$1 == "ISLAND_STAGE" && $2=="desktop" { desktop[ARGIND]=$0 }
$1 == "ISLAND_STAGE" && $2=="bootwait" { delay[ARGIND]=$3 }
$1 == "ISLAND_FRAMES" && ++seen[ARGIND]==1 {
    latency[ARGIND]=$3
    for (i=4;i<=NF;i++) if ($i>peak[ARGIND]) peak[ARGIND]=$i
}
$1 == "ISLAND_TIMING" && !(ARGIND in content) { content[ARGIND]=$6 }
END {
    validPair = (variant[1]=="original" && variant[2]!="original") ||
        (variant[1]=="lazy" && variant[2]=="deferred") ||
        (variant[1]=="deferred" && variant[2]=="reserved")
    if (version[1]!=version[2] || vm[1]!=vm[2] || desktop[1]!=desktop[2] || delay[1]!=delay[2] ||
        first[1]!=first[2] || !validPair) {
        print "Mismatched Island trials" > "/dev/stderr"
        exit 1
    }
    print "first_tab," variant[1] "_ms," variant[2] "_ms,delta_ms," variant[1] "_peak_gap_ms," variant[2] "_peak_gap_ms"
    printf "%s,%d,%d,%d,%d,%d\n", first[1], latency[1], latency[2], latency[2]-latency[1], peak[1], peak[2]
    if (version[1] && variant[2]!="shell") {
        print "first_tab," variant[1] "_content_ms," variant[2] "_content_ms,delta_ms"
        printf "%s,%d,%d,%d\n", first[1], content[1], content[2], content[2]-content[1]
    }
}' "$@"
