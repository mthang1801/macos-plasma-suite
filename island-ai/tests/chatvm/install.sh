#!/usr/bin/env bash
set -euo pipefail
[[ $EUID != 0 && $0 == /run/island/install.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw 'island.window=1' /proc/cmdline
root="$HOME/.local/share/plasma/plasmoids"
mkdir -p "$root"
[[ -d $root/org.example.islandprobe ]] || cp -r /run/island/applet "$root/org.example.islandprobe"
