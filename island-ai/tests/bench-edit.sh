#!/usr/bin/env bash
# Alternate the two readers with the same benchmark and Go toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."
export GOWORK=off GOPROXY=off GOMAXPROCS=4
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-edit-bench.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
git -C .. archive 871dfe3:island-ai go.mod go.sum internal/history internal/text | tar -x -C "$work"
cp internal/history/bench_test.go "$work/internal/history/"
go -C "$work" test -c -o "$work/before" ./internal/history
go test -c -buildvcs=false -o "$work/after" ./internal/history

out=$(mktemp -d "${TMPDIR:-/var/tmp}/island-edit-results.XXXXXXXX")
echo "Results in $out"
for round in {1..10}; do
    for version in before after; do
        echo "$round $version"
        "$work/$version" -test.run '^$' -test.bench '^BenchmarkOpen1000Messages$' \
            -test.benchmem -test.benchtime "${BENCHTIME:-1s}" >>"$out/$version.txt"
    done
done
