#!/usr/bin/env bash
set -euo pipefail
[[ $EUID != 0 && $0 == /run/island/install.sh && $(systemd-detect-virt --vm) == kvm ]]
grep -qw 'island.window=1' /proc/cmdline
root="$HOME/.local/share/plasma/plasmoids"
mkdir -p "$root"
for plugin in islandprobe islandvisible islandcatalog islandpending islandbroken; do
    dir="$root/org.example.$plugin"
    [[ ! -e $dir ]] || continue
    cp -r /run/island/applet "$dir"
    sed -i "s/org.example.islandprobe/org.example.$plugin/g" "$dir/metadata.json"
    case "$plugin" in
        islandvisible) sed -i 's/"NoDisplay": true/"NoDisplay": false/g' "$dir/metadata.json" ;;
        islandcatalog) cp /run/island/explorer.qml "$dir/contents/ui/main.qml" ;;
        islandpending) sed -i 's/\["forged"\]/[token]/' "$dir/contents/ui/main.qml" ;;
        islandbroken) sed -i '1i import Missing.Island.Test' "$dir/contents/ui/main.qml" ;;
    esac
done
