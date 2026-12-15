#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SHARED_DIR="$REPO_ROOT/shared"

if [[ ! -d "$SHARED_DIR" ]]; then
    echo "Error: shared directory not found at $SHARED_DIR" >&2
    exit 1
fi

TARGET="${1:-all}"
ALL_WIDGETS=(topbar controlcenter dock island notifications visualintelligence)

sync_widget() {
    local widget="$1"
    local widget_dir="$REPO_ROOT/plasmoids/$widget"
    local dest_dir="$widget_dir/contents/ui/shared"

    if [[ ! -f "$widget_dir/metadata.json" ]]; then
        if [[ "$TARGET" == "all" ]]; then
            echo "Skipping $widget (metadata.json not yet created)"
            return 0
        fi
        echo "Error: plasmoids/$widget/metadata.json not found" >&2
        exit 1
    fi

    rm -rf "$dest_dir"
    mkdir -p "$dest_dir"
    cp -a "$SHARED_DIR/." "$dest_dir/"
    echo "Synced shared/ -> plasmoids/$widget/contents/ui/shared/"
}

case "$TARGET" in
    all)
        for w in "${ALL_WIDGETS[@]}"; do
            sync_widget "$w"
        done
        ;;
    topbar|controlcenter|dock|island|notifications|visualintelligence)
        sync_widget "$TARGET"
        ;;
    *)
        echo "Usage: $0 [topbar|controlcenter|dock|island|notifications|visualintelligence|all]" >&2
        exit 1
        ;;
esac

