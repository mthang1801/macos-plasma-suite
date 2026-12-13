#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET="${1:-all}"
ALL_WIDGETS=(topbar controlcenter dock)

uninstall_widget() {
    local widget="$1"
    local metadata="$REPO_ROOT/plasmoids/$widget/metadata.json"

    if [[ ! -f "$metadata" ]]; then
        if [[ "$TARGET" == "all" ]]; then
            return 0
        fi
        echo "Error: widget '$widget' not found at $metadata" >&2
        exit 1
    fi

    local plugin_id
    plugin_id="$(jq -r '.KPlugin.Id' "$metadata")"
    kpackagetool6 --type Plasma/Applet -r "$plugin_id"
    echo "Removed $plugin_id"
}

case "$TARGET" in
    all)
        for w in "${ALL_WIDGETS[@]}"; do
            uninstall_widget "$w"
        done
        ;;
    topbar|controlcenter|dock)
        uninstall_widget "$TARGET"
        ;;
    *)
        echo "Usage: $0 [topbar|controlcenter|dock|all]" >&2
        exit 1
        ;;
esac

