#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HELPER="$REPO_ROOT/plasmoids/controlcenter/contents/code/suite_glass_sync.py"

LEVEL=30
TINT="keep"
DRY_RUN=0

usage() {
    cat <<EOF
Usage: $0 [options]
Synchronize macOS 27 Liquid Glass appearance profile (Clear <-> Balanced <-> Frosted)
across all active TopBar, Control Center, Dock, Dynamic Island, Notification Center, and Visual Intelligence widgets live.

Options:
  --level <0-100>                   Glass opacity/frost level (default: 30; <35 Clear, 35-74 Balanced, >=75 Frosted)
  --tint <auto|clear|dark|light|keep>
                                    Synchronize Glass Tint mode across all widgets (default: keep)
  --dry-run                         Print computed Glass profile and target widgets without applying changes
  -h, --help                        Show this help message

Examples:
  $0 --level 25 --tint auto
  $0 --level 75 --tint dark --dry-run
  $0 --level 85 --tint light
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --level)
            LEVEL="${2:?Missing value for --level}"
            shift 2
            ;;
        --tint)
            TINT="${2:?Missing value for --tint}"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if ! [[ "$LEVEL" =~ ^[0-9]+$ ]] || [[ "$LEVEL" -lt 0 || "$LEVEL" -gt 100 ]]; then
    echo "Error: --level must be an integer between 0 and 100 (got '$LEVEL')" >&2
    exit 1
fi

case "${TINT,,}" in
    keep|-1) TINT_ID=-1 ;;
    auto|0) TINT_ID=0 ;;
    clear|1) TINT_ID=1 ;;
    dark|2) TINT_ID=2 ;;
    light|3) TINT_ID=3 ;;
    *)
        echo "Error: --tint must be auto, clear, dark, light, or keep (got '$TINT')" >&2
        exit 1
        ;;
esac

ARGS=("apply" "$LEVEL" "$TINT_ID")
if [[ "$DRY_RUN" -eq 1 ]]; then
    ARGS+=("--dry-run")
fi

exec python3 -B "$HELPER" "${ARGS[@]}"

