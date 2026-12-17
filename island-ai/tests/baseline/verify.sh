#!/usr/bin/env bash
# The negative path must reject an unverified boot source before spawning KVM.
set -euo pipefail
export LC_ALL=C
cd -- "$(dirname -- "$0")"
stage=$(mktemp -d /tmp/island-reject.XXXXXXXX)
trap 'rm -r -- "$stage"' EXIT
printf 'invalid ISO' > "$stage/invalid.iso"
if ./run.sh low "$stage/invalid.iso" > "$stage/log" 2>&1; then
    echo 'Unexpected boot of invalid ISO' >&2
    exit 1
fi
grep -q 'Fedora KDE SHA-256 mismatch' "$stage/log"

gawk -f report.awk fixtures/f45-standard-default.trace > "$stage/standard"
grep -q '^media,1,1009.00,' "$stage/standard"
grep -q '^idle,11,0.00,0.99,0.99,0.99,527.45,' "$stage/standard"
gawk -f report.awk fixtures/f45-reduced-default.trace > "$stage/reduced"
grep -q '^media,1,679.00,679.00,679.00,679.00,2,60.00,7461.00,7461.00,7461.00$' "$stage/reduced"
original=fixtures/f45-standard-privacy-original.trace
lazy=fixtures/f45-standard-privacy-lazy.trace
./compare.sh "$original" "$lazy" > "$stage/pair"
grep -q '^privacy,1380,269,-1111,105,104$' "$stage/pair"
./compare.sh fixtures/f45-standard-media-{original,lazy}.trace > "$stage/media-pair"
grep -q '^media,380,457,77,1103,139$' "$stage/media-pair"
if ./compare.sh "$original" fixtures/f45-standard-media-lazy.trace >/dev/null 2>&1; then
    echo 'Compared different opening tabs' >&2
    exit 1
fi
for change in 's/standard 4096/normal 8192/' 's/6.8.1/6.7.6/' 's/ lazy$/ original/' 's/5194168/abcdef0/'; do
    sed "$change" "$lazy" > "$stage/other"
    if ./compare.sh "$original" "$stage/other" >/dev/null 2>&1; then
        echo "Compared mismatched trials: $change" >&2
        exit 1
    fi
done
if gawk -f report.awk fixtures/f45-low-swap-rejected.trace > "$stage/rejected" 2>&1; then
    echo 'Accepted an interrupted 2 GiB trace' >&2
    exit 1
fi
grep -q 'counter reset or sampling gap' "$stage/rejected"
if gawk -f report.awk fixtures/f45-standard-timer-rejected.trace > "$stage/one-frame" 2>&1; then
    echo 'Accepted a single frame as a frame interval' >&2
    exit 1
fi
grep -q 'missing or invalid frame trace' "$stage/one-frame"

# Synthetic CPU time increases by one tick per second at 100 Hz.
transcript() {
    local t=1000 i j n phase
    local -a phases=(idle)
    for ((i=0; i<$3; ++i)); do phases+=(media privacy timer shelf live); done
    echo "ISLAND_VM low 2048 synthetic Fedora-45 $1 default"
    echo "ISLAND_STAGE desktop wayland 1 plasmashell 6.7"
    echo "ISLAND_PID 1234 100"
    for phase in "${phases[@]}"; do
        echo "ISLAND_STATE ${t}000 $phase"
        n=6
        if [[ $phase == idle ]]; then n=$2; fi
        for ((j=0; j<n; ++j)); do
            echo "ISLAND_SAMPLE ${t}100000 $t 2048"
            ((++t))
        done
        if [[ $phase != idle ]]; then
            echo "ISLAND_FRAMES $phase 101 20 19 22 16 15"
            echo "ISLAND_SEEN ${t}000 $phase"
        fi
    done
    echo "ISLAND_END ${t}000"
}
transcript full 600 20 | gawk -f report.awk > "$stage/full"
grep -q '^idle,599,' "$stage/full"
grep -q '^live,100,' "$stage/full"
grep -q '^live,20,101.00,101.00,101.00,101.00,100,' "$stage/full"
transcript quick 12 1 > "$stage/good"
sed -e '1a ISLAND_TRIAL privacy original' -e 's/low 2048/normal 8192/' \
    -e '/^ISLAND_SAMPLE/s/$/ 102400 0.12/' \
    -e 's/media/tmp/g;s/live/media/g;s/shelf/live/g;s/timer/shelf/g;s/privacy/timer/g;s/tmp/privacy/g' \
    "$stage/good" > "$stage/rotated"
gawk -f report.awk "$stage/rotated" > "$stage/expanded"
grep -q '^privacy,100.00,0.12$' "$stage/expanded"
# Replay an actual instrumented boot as well as the synthetic trace.
if gawk -f report.awk fixtures/f45-normal-media-reserved-rejected.trace > "$stage/order" 2>&1; then
    echo 'Accepted a sample from the preceding state' >&2
    exit 1
fi
grep -q 'out-of-order sample' "$stage/order"
for trace in fixtures/*-stages*.trace; do
    gawk -f report.awk "$trace" > /dev/null
done
gawk -f report.awk fixtures/f45-standard-media-original-stages.trace > "$stage/actual"
grep -qx 'cold,media,3,3,456,440,887,998,0' "$stage/actual"
grep -qx 'warm,shelf,1,1,26,5,223,331,1' "$stage/actual"
# A callback is not evidence of usable content. Require a separate
# content observation at a recorded swap, independent of the settle timer.
sed -e '/^ISLAND_TRIAL/s/$/ stages1/' -e '/^ISLAND_PID/i ISLAND_STAGE bootwait 5' -e '/^ISLAND_FRAMES/s/^ISLAND_FRAMES \([a-z]*\) .*/&\nISLAND_TIMING \1 2 3 18 162 298 0/' "$stage/rotated" > "$stage/timed"
gawk -f report.awk "$stage/timed" > "$stage/stages"
grep -qx 'cold,privacy,2,3,18,101,162,298,0' "$stage/stages"
grep -qx 'warm,media,2,3,18,101,162,298,0' "$stage/stages"
sed 's/privacy original/privacy lazy/; s/18 162/18 140/' "$stage/timed" > "$stage/lazy"
./compare.sh "$stage/timed" "$stage/lazy" > "$stage/comparison"
grep -qx 'privacy,162,140,-22' "$stage/comparison"
# Move loading after the first frame, then vary the minimum height.
sed 's/ lazy / deferred /' "$stage/lazy" > "$stage/after"
sed 's/ lazy / reserved /' "$stage/lazy" > "$stage/reserved"
./compare.sh "$stage/lazy" "$stage/after" > "$stage/loader"
grep -qx 'first_tab,lazy_content_ms,deferred_content_ms,delta_ms' "$stage/loader"
./compare.sh "$stage/after" "$stage/reserved" > "$stage/reserve"
grep -qx 'first_tab,deferred_content_ms,reserved_content_ms,delta_ms' "$stage/reserve"
if ./compare.sh "$stage/reserved" "$stage/timed" >/dev/null 2>&1; then
    echo 'Reversed a trial comparison' >&2
    exit 1
fi
# A faster callback must not obscure a slower content observation.
./compare.sh fixtures/f45-normal-media-{original,solid}-stages.trace > "$stage/solid"
grep -qx 'media,181,136,-45,81,116' "$stage/solid"
grep -qx 'media,343,393,50' "$stage/solid"
# A shell without modules can only contribute a frame diagnostic.
sed 's/ original / shell /; /^ISLAND_TIMING/s/ 162 / - /' "$stage/timed" > "$stage/shell"
gawk -f report.awk "$stage/shell" > "$stage/diagnostic"
grep -qx 'cold,privacy,2,3,18,101,-,298,0' "$stage/diagnostic"
./compare.sh "$stage/timed" "$stage/shell" > "$stage/pair-shell"
grep -q 'shell_ms' "$stage/pair-shell"
if grep -q 'content_ms' "$stage/pair-shell"; then
    echo 'Reported usable content for a shell without modules' >&2
    exit 1
fi
./compare.sh fixtures/f45-normal-media-{original,shell}-stages.trace > "$stage/actual-shell"
grep -qx 'media,181,129,-52,81,206' "$stage/actual-shell"
for invalid in 's/ shell / original /' 's/ - / 162 /' 's/ shell / unknown /'; do
    if sed "$invalid" "$stage/shell" | gawk -f report.awk >/dev/null 2>&1; then
        echo "Accepted invalid diagnostic: $invalid" >&2
        exit 1
    fi
done
sed 's/ original/ lazy/' "$stage/rotated" > "$stage/legacy"
if ./compare.sh "$stage/timed" "$stage/legacy" >/dev/null 2>&1; then
    echo 'Compared two different timing protocols' >&2
    exit 1
fi
# Even a complete-looking trace needs configuration and valid timing.
sed '/ISLAND_STAGE bootwait/d' fixtures/f45-standard-media-original-stages.trace > "$stage/no-wait"
if gawk -f report.awk "$stage/no-wait" >/dev/null 2>&1; then
    echo 'Accepted missing boot timing' >&2
    exit 1
fi
for invalid in '/^ISLAND_TIMING privacy/d' '/^ISLAND_TIMING media/p' '/bootwait/p' 's/bootwait 5/bootwait x/' \
    's/18 162/18 161/' 's/18 162/170 162/' 's/162 298/162 7000/' \
    's/TIMING privacy/TIMING timer/' 's/298 0/298 -1/' 's/2 3 18/3 2 18/'; do
    if sed "$invalid" "$stage/timed" | gawk -f report.awk >/dev/null 2>&1; then
        echo "Accepted invalid stages: $invalid" >&2
        exit 1
    fi
done
for invalid in 's/privacy original/media original/' 's/privacy original/privacy unknown/' \
    '/^ISLAND_TRIAL/p' '/^ISLAND_SAMPLE/s/0.12$/101.0/'; do
    if sed "$invalid" "$stage/rotated" | gawk -f report.awk >/dev/null 2>&1; then
        echo "Accepted invalid trial: $invalid" >&2
        exit 1
    fi
done
sed 's/low 2048/low-swap 2048/' "$stage/good" > "$stage/no-swap"
if gawk -f report.awk "$stage/no-swap" >/dev/null 2>&1; then
    echo 'Accepted a swap profile without a device reading' >&2
    exit 1
fi
sed '/^ISLAND_PID/i ISLAND_SWAP 1048572 500000 150' "$stage/no-swap" | gawk -f report.awk >/dev/null
for reading in '1024 500 150' '1048572 1048573 150' '1048572 0 100'; do
    if sed "/^ISLAND_PID/i ISLAND_SWAP $reading" "$stage/no-swap" | gawk -f report.awk >/dev/null 2>&1; then
        echo 'Accepted an invalid swap device reading' >&2
        exit 1
    fi
done
gawk -f report.awk "$stage/good" > "$stage/report"
grep -q '^media,5,1.00,1.00,1.00,1.00,2.00,2.00,2.00,2.00$' "$stage/report"
grep -q '^media,1,101.00,101.00,101.00,101.00,5,19.00,22.00,22.00,22.00$' "$stage/report"
for corruption in '/ISLAND_FRAMES/d' 's/ISLAND_FRAMES media/ISLAND_FRAMES live/' \
    's/low 2048/low 4096/' 's/quick default/quick invalid/' \
    '/ISLAND_SAMPLE 1011100000/d; /ISLAND_SAMPLE 1012100000/d' \
    's/ISLAND_SAMPLE 1012100000 1012/ISLAND_SAMPLE 1012100000 10/' \
    's/ISLAND_SAMPLE 1003100000 1003/ISLAND_SAMPLE 1003100000 nan/' \
    's/ISLAND_PID 1234 100/ISLAND_PID 1234 invalid/' 's/ISLAND_END .*/ISLAND_END 1/'; do
    if sed "$corruption" "$stage/good" | gawk -f report.awk >/dev/null 2>&1; then
        echo "Accepted damaged sample: $corruption" >&2
        exit 1
    fi
done
if grep -v ISLAND_SEEN "$stage/good" | gawk -f report.awk >/dev/null 2>&1; then
    echo 'Accepted an unconfirmed tab' >&2
    exit 1
fi
if sed 's/ISLAND_SAMPLE 1003100000/ISLAND_SAMPLE 1100100000/' "$stage/good" | gawk -f report.awk >/dev/null 2>&1; then
    echo 'Accepted a gap in the time series' >&2
    exit 1
fi
if cat "$stage/good" "$stage/good" | gawk -f report.awk >/dev/null 2>&1; then
    echo 'Accepted combined runs' >&2
    exit 1
fi
echo 'PASS ISO rejection, swap profile, CPU/PSS and frame and content timing, invalid traces, sampling gaps and mixed runs'

./verify-render.sh
