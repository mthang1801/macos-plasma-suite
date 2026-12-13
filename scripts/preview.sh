#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
WIDGET="${1:-topbar}"
WIDGET_DIR="$REPO_ROOT/plasmoids/$WIDGET"
METADATA="$WIDGET_DIR/metadata.json"

if [[ ! -f "$METADATA" ]]; then
    echo "Error: widget '$WIDGET' not found at $METADATA" >&2
    exit 1
fi

"$SCRIPT_DIR/sync-shared.sh" "$WIDGET"

PLUGIN_ID="$(jq -r '.KPlugin.Id' "$METADATA")"
if [[ -z "$PLUGIN_ID" || "$PLUGIN_ID" == "null" ]]; then
    echo "Error: invalid KPlugin.Id in $METADATA" >&2
    exit 1
fi

SANDBOX="$REPO_ROOT/.sandbox/tier1"
mkdir -p "$SANDBOX"/{data/plasma/plasmoids,config,cache,state}

if [[ -d "$SANDBOX/data/plasma/plasmoids/$PLUGIN_ID" ]]; then
    XDG_DATA_HOME="$SANDBOX/data" kpackagetool6 --type Plasma/Applet -u "$WIDGET_DIR"
else
    XDG_DATA_HOME="$SANDBOX/data" kpackagetool6 --type Plasma/Applet -i "$WIDGET_DIR"
fi

echo "Launching Tier 1 isolated preview for $PLUGIN_ID (MACOS_GLASS_SANDBOX=1)..."
exec env \
    XDG_DATA_HOME="$SANDBOX/data" \
    XDG_CONFIG_HOME="$SANDBOX/config" \
    XDG_CACHE_HOME="$SANDBOX/cache" \
    XDG_STATE_HOME="$SANDBOX/state" \
    MACOS_GLASS_SANDBOX=1 \
    plasmawindowed "$PLUGIN_ID"

