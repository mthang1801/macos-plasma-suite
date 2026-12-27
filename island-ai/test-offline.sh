#!/usr/bin/env bash
# Fedora development host. No CLI, desktop session, host repo or network in the test namespace.
set -euo pipefail
umask 077
cd -- "$(dirname -- "$0")"
# Resolve an already installed SDK (including a cached Go toolchain) before
# clearing the environment. Never fetch an SDK or modules during this run.
export GOWORK=off GOPROXY=off GONOPROXY=none
goroot=$(go env GOROOT)
stage=$(mktemp -d "${TMPDIR:-/tmp}/island-tests.XXXXXXXX")
trap 'rm -r -- "$stage"' EXIT
mkdir "$stage/src"
# Tests also read the tab's files and the units of dist/.
find . -type f \( -name '*.go' -o -name go.mod -o -name go.sum -o -path './ui/*' -o -path './dist/*' \) -exec cp --parents -- '{}' "$stage/src" \;

# Stage only the pinned module archives, never the developer's whole Go cache.
cache=$(go env GOMODCACHE)/cache/download
while read -r module version _; do
    [[ $version == */go.mod ]] && continue
    [[ $module =~ ^[a-z0-9./-]+$ && $module != *..* && $version =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || exit 1
    for ext in mod info zip ziphash; do
        file="$module/@v/$version.$ext"
        mkdir -p "$stage/download/$module/@v"
        cp -- "$cache/$file" "$stage/download/$file" || {
            echo 'Prepare the module cache with GOWORK=off go mod download all' >&2
            exit 1
        }
    done
done < go.sum

args=(--unshare-all --die-with-parent --new-session --clearenv --cap-drop ALL
      --proc /proc --dev /dev --tmpfs /tmp --dir /etc --dir /home/test --dir /run/test
      --symlink usr/bin /bin --symlink usr/lib64 /lib64 --symlink usr/lib /lib
      --ro-bind "$goroot" /go --ro-bind "$stage/src" /src --chdir /src
      --setenv HOME /home/test --setenv PATH /go/bin:/usr/bin
      --setenv XDG_RUNTIME_DIR /run/test --setenv XDG_CONFIG_HOME /home/test/config
      --setenv XDG_DATA_HOME /home/test/data --setenv XDG_CACHE_HOME /home/test/cache
      --setenv GOTOOLCHAIN local --setenv GOENV off --setenv GOMAXPROCS 2
      --ro-bind "$stage/download" /download --setenv GOWORK off --setenv GOPROXY off
      --setenv GOMODCACHE /tmp/mod --setenv GOCACHE /tmp/build-cache --setenv GOFLAGS -mod=readonly)
for path in /usr/{bin,include,lib64,lib/gcc,libexec/gcc,share/dbus-1/session.conf}; do
    args+=(--ro-bind "$path" "$path")
done
if [[ -L /usr/bin/ld && -e /etc/alternatives/ld ]]; then
    args+=(--ro-bind "$(readlink -f /usr/bin/ld)" /etc/alternatives/ld)
fi
# internal/ holds the broker and the worker since they left tests/agyvm: its
# coverage total counts more code than figures from before.
ISLAND_HOST_CANARY=1 bwrap "${args[@]}" -- /bin/bash -eu <<'SANDBOX'
    chmod 700 /run/test /home/test
    [[ ! -e /run/user && ! -e /run/dbus && ! -e /sys && ! -v ISLAND_HOST_CANARY ]] || exit 1
    if command -v agy; then exit 1; fi
    echo "test:x:$UID:$(id -g):Test:/home/test:/bin/bash" >/etc/passwd
    dbus-uuidgen --ensure=/etc/machine-id
    mkdir -p /tmp/mod/cache
    cp -r /download /tmp/mod/cache/download
    exec dbus-run-session -- bash -o pipefail -euc "
        go version
        go mod verify
        go vet ./... && go vet -tags guestcycle ./internal/broker ./tests/agyvm || exit 1
        go test -timeout=90s -coverpkg=./internal/... -coverprofile=/tmp/island.out -count=1 ./tests ./internal/mcp ./internal/attach ./internal/folders ./internal/pref ./internal/voice ./internal/history ./internal/text ./internal/native ./internal/broker ./internal/worker ./internal/tunnel ./internal/sandbox ./cmd/island-ai ./tests/internal/trialtunnel
        go tool cover -func=/tmp/island.out | tail -1
        go test -timeout=180s -race -count=1 ./...
        CGO_ENABLED=0 go build -trimpath ./...
        go test -run ^$ -bench . -benchmem -benchtime=200ms -count=5 ./tests
    "
SANDBOX
