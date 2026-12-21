#!/usr/bin/env bash
# Download only the pinned Fedora packages. This script never installs them.
set -euo pipefail
umask 077
export LC_ALL=C
[[ $# == 1 || ($# == 2 && $2 == --trial-browser) ]] || { echo "Usage: $0 rpm-directory [--trial-browser]" >&2; exit 2; }
here=$(dirname -- "$(realpath "$0")")
manifest=$here/f43.sha256
if [[ ${2:-} == --trial-browser ]]; then
    manifest=$here/../../agyvm/kde/interactive/browser.sha256
fi
mkdir -p -- "$1"
cd -- "$1"
fetch() {
    local digest=$1 file=$2 repo base prefix
    prefix=${file:0:1}
    [[ $file =~ ^[a-zA-Z0-9_.+-]+\.rpm$ && $digest =~ ^[0-9a-f]{64}$ ]] || return 1
    if [[ -f $file ]] && echo "$digest  $file" | sha256sum -c --quiet - 2>/dev/null; then return 0; fi
    case $file in
        git-core-*|hidapi-*|source-foundry-hack-fonts-*) repo=releases/43/Everything/x86_64/os ;;
        *) repo=updates/43/Everything/x86_64 ;;
    esac
    for base in https://dl.fedoraproject.org/pub/fedora/linux \
             https://mirror.freedif.org/fedora/fedora/linux \
             https://archives.fedoraproject.org/pub/archive/fedora/linux; do
        if curl -fsSL --proto '=https' --max-time 180 --retry 1 --limit-rate 6M \
            "$base/$repo/Packages/${prefix,,}/$file" -o "$file.part" &&
            echo "$digest  $file.part" | sha256sum --quiet -c -; then
            mv -- "$file.part" "$file"
            return 0
        fi
    done
    echo "Unavailable or mismatched package: $file" >&2
    return 1
}
export -f fetch
# shellcheck disable=SC2016 # Positional arguments belong to the child shell.
xargs -P 4 -n 2 bash -c 'fetch "$1" "$2"' _ < "$manifest"
sha256sum --quiet --check "$manifest"
