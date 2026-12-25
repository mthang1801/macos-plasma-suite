#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET="${1:-all}"
ALL_WIDGETS=(topbar controlcenter dock island notifications visualintelligence)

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

uninstall_bridge_if_present() {
    local bridge_dir="${XDG_DATA_HOME:-$HOME/.local/share}/plasma/plasmoids/org.kde.plasma.expandingiconstaskmanager"
    if [[ -d "$bridge_dir" ]]; then
        kpackagetool6 --type Plasma/Applet -r "org.kde.plasma.expandingiconstaskmanager" || true
        echo "Removed org.kde.plasma.expandingiconstaskmanager"
    fi
}

# Island AI goes with the Island. Its conversations and the sign-in of agy stay.
if [[ "$TARGET" == "all" || "$TARGET" == "island" ]] &&
    [[ -f "${XDG_STATE_HOME:-$HOME/.local/state}/island-ai/installed" ]]; then
    if ! "$SCRIPT_DIR/setup-island-ai.sh" --remove --no-restart; then
        echo "Island AI: its removal did not end cleanly; what it said above tells what is left to do. If anything of it is left, run scripts/setup-island-ai.sh --remove." >&2
    fi
fi

case "$TARGET" in
    all)
        for w in "${ALL_WIDGETS[@]}"; do
            uninstall_widget "$w"
        done
        uninstall_bridge_if_present
        ;;
    topbar|controlcenter|island|notifications|visualintelligence)
        uninstall_widget "$TARGET"
        ;;
    dock)
        uninstall_widget "dock"
        uninstall_bridge_if_present
        ;;
    *)
        echo "Usage: $0 [topbar|controlcenter|dock|island|notifications|visualintelligence|all]" >&2
        exit 1
        ;;
esac

