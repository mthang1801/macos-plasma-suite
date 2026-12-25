#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET="${1:-all}"
ALL_WIDGETS=(topbar controlcenter dock island notifications visualintelligence)

"$SCRIPT_DIR/sync-shared.sh" "$TARGET"

USER_PLASMOID_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/plasma/plasmoids"

install_widget() {
    local widget="$1"
    local widget_dir="$REPO_ROOT/plasmoids/$widget"
    local metadata="$widget_dir/metadata.json"

    if [[ ! -f "$metadata" ]]; then
        if [[ "$TARGET" == "all" ]]; then
            return 0
        fi
        echo "Error: widget '$widget' not found at $metadata" >&2
        exit 1
    fi

    local plugin_id
    plugin_id="$(jq -r '.KPlugin.Id' "$metadata")"

    if [[ -d "$USER_PLASMOID_DIR/$plugin_id" ]]; then
        kpackagetool6 --type Plasma/Applet -u "$widget_dir"
    else
        kpackagetool6 --type Plasma/Applet -i "$widget_dir"
    fi
    echo "Installed $plugin_id into $USER_PLASMOID_DIR"
}

case "$TARGET" in
    all)
        for w in "${ALL_WIDGETS[@]}"; do
            install_widget "$w"
        done
        install_widget "dock-pin-bridge"
        ;;
    topbar|controlcenter|island|notifications|visualintelligence)
        install_widget "$TARGET"
        ;;
    dock)
        install_widget "dock"
        install_widget "dock-pin-bridge"
        ;;
    *)
        echo "Usage: $0 [topbar|controlcenter|dock|island|notifications|visualintelligence|all]" >&2
        exit 1
        ;;
esac

# Island AI, if setup-island-ai.sh switched it on: the Island above came without the AI tab.
restore_island_ai() {
    [[ -f "${XDG_STATE_HOME:-$HOME/.local/state}/island-ai/installed" ]] || return 0
    if ! "$SCRIPT_DIR/setup-island-ai.sh" --restore-tab; then
        echo "Island AI: restoring the AI tab did not end cleanly; see above, or run scripts/setup-island-ai.sh --status." >&2
    fi
}
if [[ "$TARGET" == "all" || "$TARGET" == "island" ]]; then
    restore_island_ai
fi

echo "Done! Add the widget via Plasma Edit Mode (Add Widgets) without restarting your OS."

