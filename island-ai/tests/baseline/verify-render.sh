#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
cd -- "$(dirname -- "$0")"
temp=$(mktemp -d)
trap 'rm -r -- "$temp"' EXIT

touch "$temp/bad.iso" "$temp/existing.raw"
ln -s "$temp/uncreated.raw" "$temp/link.raw"
for disk in existing.raw link.raw; do
    status=0
    ./render/prepare43.sh "$temp/bad.iso" "$temp" "$temp/$disk" 2>/dev/null || status=$?
    [[ $status == 2 ]] || { echo "Expected refusal to reuse $disk" >&2; exit 1; }
done

# The same synthetic first frame is timestamped once per tab.
awk '
/^ISLAND_VM/ { $5="Fedora-43" }
/^ISLAND_TRIAL/ { $4="render1" }
/^ISLAND_STAGE desktop/ { $6="6.7.6"; print; print "ISLAND_STACK 43 6.7.6 6.7.6 6.7.6 6.10.3"; print "ISLAND_HEALTH ext4 enforcing dbus logind sddm kwin 1.26.0"; next }
/^ISLAND_FRAMES/ { delta=$3*1000 }
/^ISLAND_TIMING/ {
    print
    print "ISLAND_RENDER", $2, "6.10.3", "opengl", 50, 100, 500, 750, 800, 1000, 1200, 2000, delta-100, delta
    next
}
{print}
' fixtures/f45-normal-media-original-stages.trace > "$temp/input"
gawk -f report.awk "$temp/input" > "$temp/results"
grep -qx 'cold,media,target,opengl,50,100,500,750,800,200,200,800,178900,100,179000' "$temp/results"
for edit in 's/STACK 43/STACK 45/' 's/6.7.6/6.8.1/g' 's/6.7.6 6.10.3/6.8.1 6.10.3/' \
    's/RENDER media 6.10.3/RENDER media 6.12.0/' '/HEALTH/d' '/HEALTH/p' 's/enforcing/permissive/' '/STACK/d' '/RENDER timer/d' '/RENDER timer/p' \
    's/RENDER media/RENDER privacy/' 's/1200 2000/1200 900/' 's/180900 181000/180900 199000/' \
    's/ opengl / unknown /' 's/50 100 500 750/-1 100 500 750/' 's/500 750 800/500 -1 800/' 's/quick default/quick software/' 's/render1/stages1/'; do
    if sed "$edit" "$temp/input" | gawk -f report.awk >/dev/null 2>&1; then
        echo "Accepted invalid rendering trial: $edit" >&2
        exit 1
    fi
done

for trace in fixtures/f*-render-*.trace; do
    gawk -f report.awk "$trace" > "$temp/results"
    case $trace in
        fixtures/f43-*) grep -q '^cold,media,target,' "$temp/results" ;;
        fixtures/f45-*) grep -q '^cold,media,control,' "$temp/results" ;;
    esac
done

if gawk -f report.awk fixtures/f43-clock-rejected.trace > "$temp/bad" 2>&1; then
    echo 'Accepted a sample older than the tab transition' >&2
    exit 1
fi
grep -q 'out-of-order sample' "$temp/bad"
if sed 's/6\.11\.2/6.12.0/g' fixtures/f45-render-default-1.trace |
    gawk -f report.awk >/dev/null 2>&1; then
    echo 'Accepted a control with a different Qt release' >&2
    exit 1
fi

if gawk -f report.awk fixtures/f43-software-order-rejected.trace > "$temp/bad" 2>&1; then
    echo 'QML delivery preceded the direct swap observer' >&2
    exit 1
fi
grep -q 'render order' "$temp/bad"
sed -e 's/quick default/quick software/' -e 's/ opengl / software /' -e 's/500 750 800/500 -1 800/' "$temp/input" |
    gawk -f report.awk > "$temp/software"
grep -qx 'cold,media,target,software,50,100,500,-1,800,200,200,800,178900,100,179000' "$temp/software"
if gawk -f report.awk fixtures/f43-software-reordered-rejected.trace >/dev/null 2>&1; then
    echo 'Missing same-thread evidence' >&2
    exit 1
fi
sed '/^ISLAND_RENDER/s/$/ inline/' fixtures/f43-software-order-rejected.trace > "$temp/inline"
gawk -f report.awk "$temp/inline" > "$temp/observed"
grep -qx 'cold,media,target,software,485,507,2879,-1,40556,4331,4,403,-,-,76' "$temp/observed"
for edit in 's/ software / opengl /' 's/45452 45370/45452 45000/' 's/inline/unknown/'; do
    if sed "$edit" "$temp/inline" | gawk -f report.awk >/dev/null 2>&1; then
        echo "Invalid inline observer: $edit" >&2
        exit 1
    fi
done
./render/summary.sh fixtures/f43-render-default-1.trace fixtures/f45-render-default-1.trace > "$temp/summary"
grep -qx 'target,43,opengl,media,8.20,91.71,24.17,1.99,13.24,139,353,89,457.92,10,16' "$temp/summary"
grep -qx 'control,45,opengl,media,7.73,144.12,19.15,13.96,12.13,197,364,133,580.70,7,12' "$temp/summary"
if ./render/summary.sh fixtures/f45-normal-media-original-stages.trace >/dev/null 2>&1; then
    echo 'Accepted an earlier trace without native timing' >&2
    exit 1
fi
echo 'PASS render stages, saved traces, cold summaries and target identity'
