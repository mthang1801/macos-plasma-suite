#!/usr/bin/env bash
set -euo pipefail

SIDEBAR_OPACITY="100"
DRY_RUN=0
DO_RESTORE=0
RESTORE_DIR=""
RESTART_DOLPHIN=0

usage() {
    cat <<EOF
Usage: $0 [options]
Enforce a solid fixed theme background in Dolphin by disabling transparent
views in Darkly, KWin BlurPlus/ForceBlur, and active Kvantum themes, while
backing up existing configs for rollback.

Options:
  --dry-run                    Preview planned config changes without writing files
  --sidebar-opacity <0-100>    Dolphin sidebar opacity percentage (default: 100)
  --restore [backup-dir]       Restore configs from backup-dir (or latest backup)
  --restart-dolphin            Close running Dolphin windows and relaunch cleanly
  -h, --help                   Show this help message

Examples:
  $0 --dry-run
  $0 --restart-dolphin
  $0 --restore --restart-dolphin
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --sidebar-opacity)
            SIDEBAR_OPACITY="${2:?Missing value for --sidebar-opacity}"
            shift 2
            ;;
        --restore)
            DO_RESTORE=1
            if [[ $# -ge 2 && "${2}" != -* ]]; then
                RESTORE_DIR="$2"
                shift 2
            else
                shift
            fi
            ;;
        --restart-dolphin)
            RESTART_DOLPHIN=1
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

if ! [[ "$SIDEBAR_OPACITY" =~ ^[0-9]+$ ]] || [[ "$SIDEBAR_OPACITY" -lt 0 || "$SIDEBAR_OPACITY" -gt 100 ]]; then
    echo "Error: --sidebar-opacity must be an integer between 0 and 100 (got '$SIDEBAR_OPACITY')" >&2
    exit 1
fi

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
BACKUP_BASE="$DATA_DIR/macos-plasma-suite/backups-dolphin"

reconfigure_kwin_if_reachable() {
    local qdbus_bin
    qdbus_bin="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"
    if [[ -n "$qdbus_bin" ]] \
        && "$qdbus_bin" org.kde.KWin /KWin org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
        "$qdbus_bin" org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
    fi
}

restart_dolphin_if_requested() {
    if [[ "$RESTART_DOLPHIN" -ne 1 ]]; then
        return 0
    fi

    if pidof dolphin >/dev/null 2>&1; then
        echo "Closing running Dolphin instances..."
        if command -v kquitapp6 >/dev/null 2>&1; then
            kquitapp6 dolphin >/dev/null 2>&1 || true
        fi
        for _ in $(seq 1 15); do
            pidof dolphin >/dev/null 2>&1 || break
            sleep 0.2
        done
        if pidof dolphin >/dev/null 2>&1; then
            pkill -x dolphin >/dev/null 2>&1 || true
            sleep 0.3
        fi
    fi

    if command -v dolphin >/dev/null 2>&1; then
        nohup dolphin >/dev/null 2>&1 </dev/null &
        echo "Relaunched Dolphin cleanly in background."
    fi
}

if [[ "$DO_RESTORE" -eq 1 ]]; then
    if [[ -z "$RESTORE_DIR" ]]; then
        if [[ ! -d "$BACKUP_BASE" ]]; then
            echo "Error: No backup directory found at $BACKUP_BASE" >&2
            exit 1
        fi
        RESTORE_DIR="$(find "$BACKUP_BASE" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1)"
    fi

    if [[ -z "$RESTORE_DIR" || ! -d "$RESTORE_DIR" ]]; then
        echo "Error: Backup directory not found: ${RESTORE_DIR:-<none>}" >&2
        exit 1
    fi

    restored_any=0
    mkdir -p "$CONFIG_DIR"
    for fname in darklyrc kwinrc; do
        if [[ -f "$RESTORE_DIR/$fname" ]]; then
            cp -a "$RESTORE_DIR/$fname" "$CONFIG_DIR/$fname"
            echo "Restored $CONFIG_DIR/$fname from $RESTORE_DIR/$fname"
            restored_any=1
        fi
    done

    if [[ -d "$RESTORE_DIR/Kvantum" ]]; then
        while IFS= read -r -d '' kvfile; do
            rel="${kvfile#"$RESTORE_DIR/"}"
            mkdir -p "$CONFIG_DIR/$(dirname "$rel")"
            cp -a "$kvfile" "$CONFIG_DIR/$rel"
            echo "Restored $CONFIG_DIR/$rel from $kvfile"
            restored_any=1
        done < <(find "$RESTORE_DIR/Kvantum" -type f -name '*.kvconfig' -print0)
    fi

    if [[ "$restored_any" -eq 0 ]]; then
        echo "Error: No Dolphin theme backups found inside $RESTORE_DIR" >&2
        exit 1
    fi

    reconfigure_kwin_if_reachable
    restart_dolphin_if_requested
    exit 0
fi

ACTIVE_KVANTUM_THEME=""
ACTIVE_KVCONFIG=""
if [[ -f "$CONFIG_DIR/Kvantum/kvantum.kvconfig" ]]; then
    ACTIVE_KVANTUM_THEME="$(python3 - "$CONFIG_DIR/Kvantum/kvantum.kvconfig" <<'PY'
import sys
path = sys.argv[1]
in_gen = False
theme = ""
with open(path, "r", encoding="utf-8", errors="replace") as f:
    for raw in f:
        s = raw.strip()
        if s.startswith("[") and s.endswith("]"):
            in_gen = (s == "[General]")
            continue
        if in_gen and s.startswith("theme="):
            theme = s.split("=", 1)[1].strip()
            break
print(theme)
PY
)"
    if [[ -n "$ACTIVE_KVANTUM_THEME" && -f "$CONFIG_DIR/Kvantum/$ACTIVE_KVANTUM_THEME/$ACTIVE_KVANTUM_THEME.kvconfig" ]]; then
        ACTIVE_KVCONFIG="$CONFIG_DIR/Kvantum/$ACTIVE_KVANTUM_THEME/$ACTIVE_KVANTUM_THEME.kvconfig"
    fi
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "=== Dolphin Background Fix (DRY-RUN) ==="
    if command -v kreadconfig6 >/dev/null 2>&1; then
        cur_tv="$(kreadconfig6 --file "$CONFIG_DIR/darklyrc" --group Style --key TransparentDolphinView --default "<unset>")"
        cur_vo="$(kreadconfig6 --file "$CONFIG_DIR/darklyrc" --group Style --key DolphinViewOpacity --default "<unset>")"
        cur_so="$(kreadconfig6 --file "$CONFIG_DIR/darklyrc" --group Style --key DolphinSidebarOpacity --default "<unset>")"
        echo "  Darkly ($CONFIG_DIR/darklyrc):"
        echo "    TransparentDolphinView: $cur_tv -> false"
        echo "    DolphinViewOpacity:     $cur_vo -> 100"
        echo "    DolphinSidebarOpacity:  $cur_so -> $SIDEBAR_OPACITY"
    else
        echo "  Error: kreadconfig6/kwriteconfig6 not found" >&2
        exit 1
    fi

    python3 - "$CONFIG_DIR/kwinrc" "${ACTIVE_KVCONFIG:-}" <<'PY'
import os, sys

kwinrc_path = sys.argv[1]
kvconfig_path = sys.argv[2]

if os.path.isfile(kwinrc_path):
    in_bp = False
    found_wc = None
    with open(kwinrc_path, "r", encoding="utf-8", errors="replace") as f:
        for raw in f:
            s = raw.strip()
            if s.startswith("[") and s.endswith("]"):
                in_bp = (s == "[Effect-blurplus]")
                continue
            if in_bp and raw.startswith("WindowClasses="):
                found_wc = raw[len("WindowClasses="):].rstrip("\r\n")
                break
    print(f"  KWin ({kwinrc_path}):")
    if found_wc is not None and "org.kde.dolphin" in found_wc.split("\\n"):
        print("    [Effect-blurplus] WindowClasses: would remove 'org.kde.dolphin'")
    else:
        print("    [Effect-blurplus] WindowClasses: 'org.kde.dolphin' not present (no change)")
else:
    print(f"  KWin ({kwinrc_path}): file not present (no change)")

if kvconfig_path and os.path.isfile(kvconfig_path):
    with open(kvconfig_path, "r", encoding="utf-8", errors="replace") as f:
        lines = f.readlines()
    print(f"  Kvantum ({kvconfig_path}):")
    changed_kv = False
    for raw in lines:
        s = raw.strip()
        if s.lower().startswith("transparent_dolphin_view="):
            val = s.split("=", 1)[1].strip().lower()
            if val != "false":
                print(f"    transparent_dolphin_view: {val} -> false")
                changed_kv = True
        elif s.lower().startswith("opaque="):
            rhs = s.split("=", 1)[1]
            items = [x.strip() for x in rhs.split(",") if x.strip()]
            if "dolphin" not in items:
                print("    opaque: would append 'dolphin'")
                changed_kv = True
    if not changed_kv:
        print("    already enforces opaque Dolphin (no change)")
PY
    exit 0
fi

if ! command -v kwriteconfig6 >/dev/null 2>&1; then
    echo "Error: kwriteconfig6 command not found" >&2
    exit 1
fi

BACKUP_DIR="$BACKUP_BASE/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$BACKUP_DIR"
for fname in darklyrc kwinrc; do
    if [[ -f "$CONFIG_DIR/$fname" ]]; then
        cp -a "$CONFIG_DIR/$fname" "$BACKUP_DIR/$fname"
    fi
done
if [[ -n "$ACTIVE_KVCONFIG" && -f "$ACTIVE_KVCONFIG" ]]; then
    rel_kv="${ACTIVE_KVCONFIG#"$CONFIG_DIR/"}"
    mkdir -p "$BACKUP_DIR/$(dirname "$rel_kv")"
    cp -a "$ACTIVE_KVCONFIG" "$BACKUP_DIR/$rel_kv"
fi
echo "Backup created: $BACKUP_DIR"
echo "Rollback anytime: $0 --restore \"$BACKUP_DIR\""

# 1. Enforce solid Dolphin view & sidebar in Darkly widget style
mkdir -p "$CONFIG_DIR"
kwriteconfig6 --file "$CONFIG_DIR/darklyrc" --group Style --key TransparentDolphinView false
kwriteconfig6 --file "$CONFIG_DIR/darklyrc" --group Style --key DolphinViewOpacity 100
kwriteconfig6 --file "$CONFIG_DIR/darklyrc" --group Style --key DolphinSidebarOpacity "$SIDEBAR_OPACITY"
echo "Updated $CONFIG_DIR/darklyrc (TransparentDolphinView=false, DolphinViewOpacity=100, DolphinSidebarOpacity=$SIDEBAR_OPACITY)"

# 2. Remove org.kde.dolphin from KWin [Effect-blurplus] WindowClasses= (preserving all other classes)
if [[ -f "$CONFIG_DIR/kwinrc" ]]; then
    python3 - "$CONFIG_DIR/kwinrc" <<'PY'
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8", errors="replace") as f:
    lines = f.readlines()

in_bp = False
changed = False
out = []
for raw in lines:
    s = raw.strip()
    if s.startswith("[") and s.endswith("]"):
        in_bp = (s == "[Effect-blurplus]")
        out.append(raw)
        continue
    if in_bp and raw.startswith("WindowClasses="):
        nl = "\r\n" if raw.endswith("\r\n") else ("\n" if raw.endswith("\n") else "")
        body = raw[len("WindowClasses="):].rstrip("\r\n")
        parts = body.split("\\n")
        if "org.kde.dolphin" in parts:
            filtered = [p for p in parts if p != "org.kde.dolphin"]
            out.append("WindowClasses=" + "\\n".join(filtered) + nl)
            changed = True
        else:
            out.append(raw)
        continue
    out.append(raw)

if changed:
    with open(path, "w", encoding="utf-8") as f:
        f.writelines(out)
    print(f"Updated {path} (removed org.kde.dolphin from [Effect-blurplus] WindowClasses)")
else:
    print(f"Checked {path} (org.kde.dolphin already absent from [Effect-blurplus] WindowClasses)")
PY
fi

# 3. Also harden active Kvantum theme if present (covers future style switch to Kvantum)
if [[ -n "$ACTIVE_KVCONFIG" && -f "$ACTIVE_KVCONFIG" ]]; then
    python3 - "$ACTIVE_KVCONFIG" <<'PY'
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8", errors="replace") as f:
    lines = f.readlines()

changed = False
out = []
for raw in lines:
    nl = "\r\n" if raw.endswith("\r\n") else ("\n" if raw.endswith("\n") else "")
    body = raw.rstrip("\r\n")
    stripped = body.strip()
    if stripped.lower().startswith("transparent_dolphin_view="):
        key, val = body.split("=", 1)
        if val.strip().lower() != "false":
            out.append(f"{key}=false{nl}")
            changed = True
        else:
            out.append(raw)
    elif stripped.lower().startswith("opaque="):
        key, rhs = body.split("=", 1)
        items = [x.strip() for x in rhs.split(",") if x.strip()]
        if "dolphin" not in items:
            items.append("dolphin")
            out.append(f"{key}={','.join(items)}{nl}")
            changed = True
        else:
            out.append(raw)
    else:
        out.append(raw)

if changed:
    with open(path, "w", encoding="utf-8") as f:
        f.writelines(out)
    print(f"Updated {path} (transparent_dolphin_view=false, dolphin in opaque)")
else:
    print(f"Checked {path} (already opaque for Dolphin)")
PY
fi

reconfigure_kwin_if_reachable

if [[ "$RESTART_DOLPHIN" -eq 1 ]]; then
    restart_dolphin_if_requested
else
    echo "Note: Close and reopen Dolphin (or re-run with --restart-dolphin) to apply the solid background immediately."
fi

