#!/usr/bin/env bash
# One row per accepted quick boot, in argument order. No pooling across OSes.
set -euo pipefail
export LC_ALL=C
[[ $# -gt 0 ]] || { echo "Usage: $0 run.trace [...]" >&2; exit 2; }
here=$(cd -- "$(dirname -- "$0")" && pwd)
echo 'group,fedora,api,tab,expose_ms,expose_to_sync_ms,sync_ms,render_ms,render_end_to_qml_ms,first_ms,content_ms,cold_gap_peak_ms,idle_pss_mib,warm_first_min_ms,warm_first_max_ms'
for trace in "$@"; do
    gawk -f "$here/../report.awk" -- "$trace" | gawk -F, '
        $1=="idle" && NF==10 { idle=$7 }
        NF==11 && $2==1 { gap[$1]=$11 }
        $1=="cold" && NF==9 { first=$6; content=$7 }
        $1=="warm" && NF==9 {
            if (!warm || $6<lo) lo=$6
            if (!warm || $6>hi) hi=$6
            warm++
        }
        $1=="cold" && NF==15 {
            if (++n!=1 || warm!=4 || !($2 in gap)) exit 1
            printf "%s,%s,%s,%s,%.2f,%.2f,%.2f,%.2f,%.2f,%d,%d,%d,%.2f,%d,%d\n",
                $3, ($3=="target" ? 43 : 45), $4, $2, $7/1000, ($9-$7)/1000, $10/1000,
                $12/1000, $15/1000, first, content, gap[$2], idle, lo, hi
        }
        END { if (n!=1) exit 1 }
    '
done
