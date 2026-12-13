#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

WIDTH=1440
HEIGHT=900
RESET=0
WITH_APP=0
USE_BWRAP=0
LIGHT_MODE=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --width)
            WIDTH="${2:?Missing value for --width}"
            shift 2
            ;;
        --height)
            HEIGHT="${2:?Missing value for --height}"
            shift 2
            ;;
        --reset)
            RESET=1
            shift
            ;;
        --with-app)
            WITH_APP=1
            shift
            ;;
        --bwrap)
            USE_BWRAP=1
            shift
            ;;
        --light)
            LIGHT_MODE=1
            shift
            ;;
        -h|--help)
            cat <<EOF
Usage: $0 [options]
  --width N     Nested window width (default: 1440)
  --height N    Nested window height (default: 900)
  --reset       Reset .sandbox/tier2 state before starting
  --with-app    Launch Konsole inside sandbox to test active app tracking
  --bwrap       Isolate real \$HOME inside a bubblewrap mount namespace
  --light       Boot sandbox in Breeze Light theme (default: Breeze Dark)
EOF
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

SANDBOX="$REPO_ROOT/.sandbox/tier2"
if [[ "$RESET" -eq 1 ]]; then
    rm -rf "$SANDBOX"
fi

"$SCRIPT_DIR/sync-shared.sh" all

mkdir -p "$SANDBOX"/{home,data/plasma/plasmoids,config,cache,state}

cat > "$SANDBOX/config/kwinrc" <<'EOF'
[Plugins]
blurEnabled=true
EOF

if [[ "$LIGHT_MODE" -eq 1 ]]; then
    COLOR_SCHEME="BreezeLight"
    PLASMA_THEME="breeze-light"
    ICON_THEME="breeze"
else
    COLOR_SCHEME="BreezeDark"
    PLASMA_THEME="breeze-dark"
    ICON_THEME="breeze-dark"
fi

if [[ ! -f "$SANDBOX/config/kdeglobals" || "$RESET" -eq 1 || "$LIGHT_MODE" -eq 1 ]]; then
    cat > "$SANDBOX/config/kdeglobals" <<EOF
[General]
ColorScheme=$COLOR_SCHEME

[Icons]
Theme=$ICON_THEME
EOF
fi

if [[ ! -f "$SANDBOX/config/plasmarc" || "$RESET" -eq 1 || "$LIGHT_MODE" -eq 1 ]]; then
    cat > "$SANDBOX/config/plasmarc" <<EOF
[Theme]
name=$PLASMA_THEME
EOF
fi

for metadata in "$REPO_ROOT"/plasmoids/*/metadata.json; do
    [[ -f "$metadata" ]] || continue
    widget_dir="$(dirname "$metadata")"
    plugin_id="$(jq -r '.KPlugin.Id' "$metadata")"
    if [[ -d "$SANDBOX/data/plasma/plasmoids/$plugin_id" ]]; then
        XDG_DATA_HOME="$SANDBOX/data" kpackagetool6 --type Plasma/Applet -u "$widget_dir"
    else
        XDG_DATA_HOME="$SANDBOX/data" kpackagetool6 --type Plasma/Applet -i "$widget_dir"
    fi
done

SANDBOX_SOCKET="wayland-macos-glass-$$"

echo "Starting Tier 2 nested KDE Plasma sandbox (${WIDTH}x${HEIGHT}, socket: $SANDBOX_SOCKET)..."
echo "Close the nested KWin window to exit cleanly."

CMD=(
    dbus-run-session -- env
    "HOME=$SANDBOX/home"
    "XDG_CONFIG_HOME=$SANDBOX/config"
    "XDG_DATA_HOME=$SANDBOX/data"
    "XDG_CACHE_HOME=$SANDBOX/cache"
    "XDG_STATE_HOME=$SANDBOX/state"
    "SANDBOX_ROOT=$SANDBOX"
    "SANDBOX_DEMO_APP=$WITH_APP"
    "MACOS_GLASS_SANDBOX=1"
    kwin_wayland
    --socket "$SANDBOX_SOCKET"
    --width "$WIDTH"
    --height "$HEIGHT"
    --xwayland
    --no-lockscreen
    --no-global-shortcuts
    --no-kactivities
    --exit-with-session "$SCRIPT_DIR/_sandbox_session.sh"
)

if [[ "$USE_BWRAP" -eq 1 ]]; then
    if ! command -v bwrap >/dev/null 2>&1; then
        echo "Error: bwrap not found" >&2
        exit 1
    fi
    if [[ "$REPO_ROOT" == "$HOME/"* ]]; then
        rel_repo="${REPO_ROOT#"$HOME/"}"
        mkdir -p "$SANDBOX/home/$rel_repo"
    fi
    exec bwrap \
        --dev-bind / / \
        --bind "$SANDBOX/home" "$HOME" \
        --bind "$REPO_ROOT" "$REPO_ROOT" \
        "${CMD[@]}"
else
    exec "${CMD[@]}"
fi

