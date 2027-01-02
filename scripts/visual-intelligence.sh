#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ENGINE="$REPO_ROOT/plasmoids/visualintelligence/contents/code/vi_engine.py"

usage() {
    cat <<EOF
Usage: $0 [options]
Trigger macOS 27 Visual Intelligence overlay on KDE Plasma 6 (or invoke the engine from CLI).

Options:
  (no args)                 Activate active Visual Intelligence Top Bar widget (triggers Shift+Meta+Space overlay)
  --bind-shortcut           Ensure com.macosglass.visualintelligence widget is bound to Meta+Shift+Space
  --capture <mode>          Run capture backend directly (monitor | fullscreen | window | region | clipboard)
  --analyze <image-path>    Analyze an image file locally (OCR + QR + Entities) and print JSON
  --lang <code>             Tesseract language(s) for --analyze (default: eng)
  --langs                   List available Tesseract OCR languages and tessdata directory
  -h, --help                Show this help message
EOF
}

if [[ $# -eq 0 ]]; then
    QDBUS_BIN="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"
    if [[ -z "$QDBUS_BIN" ]]; then
        echo "Error: qdbus / qdbus-qt6 not found" >&2
        exit 1
    fi
    JS='
    let targetId = -1;
    const ps = panels();
    for (let i = 0; i < ps.length && targetId < 0; ++i) {
        if (ps[i].location !== "top") continue;
        const ws = ps[i].widgets();
        for (let j = 0; j < ws.length; ++j) {
            if (ws[j].type === "com.macosglass.visualintelligence") {
                targetId = ws[j].id;
                if (!ws[j].globalShortcut || String(ws[j].globalShortcut).length === 0) {
                    ws[j].globalShortcut = "Meta+Shift+Space";
                }
                break;
            }
        }
    }
    print("__VI_ID__=" + targetId);
    '
    RAW="$("$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$JS")"
    VI_ID="$(printf '%s\n' "$RAW" | sed -n 's/^__VI_ID__=//p' | tail -n 1)"
    if [[ -z "$VI_ID" || "$VI_ID" == "-1" ]]; then
        echo "Error: No com.macosglass.visualintelligence widget found on Top Panel." >&2
        echo "Add it with: $SCRIPT_DIR/apply-topbar-layout.sh --ensure-visualintelligence --restart" >&2
        exit 1
    fi
    exec "$QDBUS_BIN" org.kde.kglobalaccel /component/plasmashell invokeShortcut "activate widget $VI_ID"
fi

case "${1:-}" in
    --bind-shortcut)
        QDBUS_BIN="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"
        if [[ -z "$QDBUS_BIN" ]]; then
            echo "Error: qdbus-qt6 / qdbus6 / qdbus not found" >&2
            exit 1
        fi
        "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript '
        let bound = false;
        const ps = panels();
        for (let i = 0; i < ps.length && !bound; ++i) {
            const ws = ps[i].widgets();
            for (let j = 0; j < ws.length; ++j) {
                if (ws[j].type === "com.macosglass.visualintelligence") {
                    ws[j].globalShortcut = "Meta+Shift+Space";
                    bound = true;
                    print("Bound Meta+Shift+Space to com.macosglass.visualintelligence#" + ws[j].id);
                    break;
                }
            }
        }
        if (!bound) print("No com.macosglass.visualintelligence widget found.");
        '
        ;;
    --capture)
        MODE="${2:?Missing value for --capture}"
        exec python3 -B "$ENGINE" capture --mode "$MODE"
        ;;
    --analyze)
        IMG="${2:?Missing image path for --analyze}"
        shift 2
        LANG_CODE="eng"
        if [[ "${1:-}" == "--lang" ]]; then
            LANG_CODE="${2:?Missing value for --lang}"
        fi
        exec python3 -B "$ENGINE" analyze --image "$IMG" --lang "$LANG_CODE"
        ;;
    --langs)
        exec python3 -B "$ENGINE" langs
        ;;
    -h|--help)
        usage
        ;;
    *)
        echo "Unknown option: $1" >&2
        usage >&2
        exit 1
        ;;
esac
