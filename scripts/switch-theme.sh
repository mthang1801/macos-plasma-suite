#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HELPER="$REPO_ROOT/plasmoids/controlcenter/contents/code/theme_switcher.py"

ACTION=""
JSON_OUT=0
EXTRA_ARGS=()

usage() {
    cat <<EOF
Usage: $0 <toggle|dark|light|status> [options]
Switch the macOS Sequoia / Tahoe theme between Light and Dark mode live without
restarting plasmashell or altering TopBar/Dock panel layouts and pinned icons.

Options:
  --keep-wallpaper             Leave the Plasma-Tahoe wallpaper as it is too (your own picture always stays)
  --no-glass-sync              Do not set macosglass widgets to Auto tint mode
  --style <keep|darkly|kvantum|breeze>
                               Also override Qt Application Style (default: keep)
  --cursor <keep|auto|mactahoe|whitesur>
                               Pointer theme selection (default: auto)
  --dry-run                    Preview resolved theme targets without applying changes
  --json                       Print raw JSON output from theme_switcher.py
  -h, --help                   Show this help message

Examples:
  $0 toggle
  $0 light
  $0 dark --keep-wallpaper
  $0 status
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        toggle|dark|light|status)
            if [[ -n "$ACTION" ]]; then
                echo "Error: Multiple actions provided ('$ACTION' and '$1')" >&2
                exit 1
            fi
            ACTION="$1"
            shift
            ;;
        --keep-wallpaper|--no-glass-sync|--dry-run)
            EXTRA_ARGS+=("$1")
            shift
            ;;
        --style)
            EXTRA_ARGS+=("--style" "${2:?Missing value for --style}")
            shift 2
            ;;
        --cursor)
            EXTRA_ARGS+=("--cursor" "${2:?Missing value for --cursor}")
            shift 2
            ;;
        --json)
            JSON_OUT=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option or action: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

ACTION="${ACTION:-status}"
if [[ ! -f "$HELPER" ]]; then
    echo "Error: Helper not found at $HELPER" >&2
    exit 1
fi

OUT="$(python3 -B "$HELPER" "$ACTION" "${EXTRA_ARGS[@]}")"
if [[ "$JSON_OUT" -eq 1 ]]; then
    printf '%s\n' "$OUT"
    exit 0
fi

python3 - "$ACTION" "$OUT" <<'PY'
import json, sys
action, raw = sys.argv[1], sys.argv[2]
d = json.loads(raw)
if action == "status":
    print(f"Current mode : {d.get('mode')}")
    print(f"Color scheme : {d.get('colorScheme')}")
    print(f"Plasma style : {d.get('plasmaTheme')}")
    print(f"Icon theme   : {d.get('iconTheme')}")
    print(f"Cursor theme : {d.get('cursorTheme')}")
    print(f"Aurorae      : {d.get('auroraeTheme') or '(unchanged)'}")
    print(f"GTK theme    : {d.get('gtkTheme') or '(unchanged)'}")
elif d.get("dryRun"):
    print(f"[DRY-RUN] {d.get('previous')} -> {d.get('mode')} (Color={d.get('colorScheme')}, Plasma={d.get('plasmaTheme')}, Icons={d.get('iconTheme')}, Aurorae={d.get('auroraeTheme')}, GTK={d.get('gtkTheme')})")
else:
    print(f"Switched {d.get('previous')} -> {d.get('mode')}: Colors={d.get('colorScheme')}, Plasma={d.get('plasmaTheme')}, Icons={d.get('iconTheme')}, WidgetsAutoSync={d.get('widgetsSynced')}")
PY

