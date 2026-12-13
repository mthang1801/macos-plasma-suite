#!/usr/bin/env bash
set -euo pipefail

SCREEN_ARG="0"
HEIGHT=""
STANDALONE_DOCK=0
BACKDROP="blur"
DRY_RUN=0
DO_RESTORE=0
RESTORE_DIR=""
DO_RESTART=0

usage() {
    cat <<EOF
Usage: $0 [options]
Configure a floating macOS Liquid Glass Dock bottom panel (com.macosglass.dock)
while importing existing pinned launchers cleanly and backing up Plasma configs.

Options:
  --dry-run                    Preview planned Dock layout and launcher migration without changing files
  --screen <N>                 Target screen index (default: 0)
  --all-screens                Apply to existing bottom panels on all screens
  --height <N>                 Bottom panel thickness in px (default: 76 for blur, 92 for popout)
  --standalone-dock            Remove dev.xarbit.appgrid if present and enable Launchpad inside Dock
  --keep-appgrid               Preserve dev.xarbit.appgrid if present and avoid duplicate Launchpad (default)
  --backdrop <blur|popout>     Dock backdrop style (default: blur)
  --restore [backup-dir]       Restore configs from backup-dir (or latest backup)
  --restart                    Restart user plasmashell after apply/restore
  -h, --help                   Show this help message

Examples:
  $0 --dry-run
  $0 --screen 0 --keep-appgrid --backdrop blur --restart
  $0 --standalone-dock --backdrop popout --restart
  $0 --restore --restart
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --screen)
            SCREEN_ARG="${2:?Missing value for --screen}"
            shift 2
            ;;
        --all-screens)
            SCREEN_ARG="all"
            shift
            ;;
        --height)
            HEIGHT="${2:?Missing value for --height}"
            shift 2
            ;;
        --standalone-dock)
            STANDALONE_DOCK=1
            shift
            ;;
        --keep-appgrid)
            STANDALONE_DOCK=0
            shift
            ;;
        --backdrop)
            BACKDROP="${2:?Missing value for --backdrop}"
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
        --restart)
            DO_RESTART=1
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

case "$BACKDROP" in
    blur)
        BACKDROP_MODE=0
        HEIGHT="${HEIGHT:-76}"
        ;;
    popout)
        BACKDROP_MODE=1
        HEIGHT="${HEIGHT:-92}"
        ;;
    *)
        echo "Error: --backdrop must be 'blur' or 'popout' (got '$BACKDROP')" >&2
        exit 1
        ;;
esac

if [[ "$SCREEN_ARG" != "all" ]] && ! [[ "$SCREEN_ARG" =~ ^[0-9]+$ ]]; then
    echo "Error: --screen must be a non-negative integer (or use --all-screens), got '$SCREEN_ARG'" >&2
    exit 1
fi

if ! [[ "$HEIGHT" =~ ^[0-9]+$ ]] || [[ "$HEIGHT" -lt 40 || "$HEIGHT" -gt 140 ]]; then
    echo "Error: --height must be between 40 and 140 (got '$HEIGHT')" >&2
    exit 1
fi

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
BACKUP_BASE="$DATA_DIR/macos-plasma-suite/backups"

restart_plasmashell_if_requested() {
    if [[ "$DO_RESTART" -eq 1 ]]; then
        echo "Restarting plasma-plasmashell..."
        systemctl --user restart plasma-plasmashell
    else
        echo "Note: Run the following command (or re-run with --restart) for plasmashell to reload the Dock panel:"
        echo "  systemctl --user restart plasma-plasmashell"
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
    for fname in plasma-org.kde.plasma.desktop-appletsrc plasmashellrc; do
        if [[ -f "$RESTORE_DIR/$fname" ]]; then
            cp -a "$RESTORE_DIR/$fname" "$CONFIG_DIR/$fname"
            echo "Restored $CONFIG_DIR/$fname from $RESTORE_DIR/$fname"
            restored_any=1
        fi
    done

    if [[ "$restored_any" -eq 0 ]]; then
        echo "Error: No Plasma config backups found inside $RESTORE_DIR" >&2
        exit 1
    fi

    restart_plasmashell_if_requested
    exit 0
fi

if ! command -v qdbus >/dev/null 2>&1; then
    echo "Error: qdbus command not found" >&2
    exit 1
fi

if ! qdbus org.kde.plasmashell /PlasmaShell org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
    echo "Error: org.kde.plasmashell D-Bus service is not reachable in this session." >&2
    exit 1
fi

if [[ "$DRY_RUN" -eq 0 ]]; then
    BACKUP_DIR="$BACKUP_BASE/$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$BACKUP_DIR"
    for fname in plasma-org.kde.plasma.desktop-appletsrc plasmashellrc; do
        if [[ -f "$CONFIG_DIR/$fname" ]]; then
            cp -a "$CONFIG_DIR/$fname" "$BACKUP_DIR/$fname"
        fi
    done
    echo "Backup created: $BACKUP_DIR"
    echo "Rollback anytime: $0 --restore \"$BACKUP_DIR\""
fi

PHASE1_JS="$(cat <<EOF
const SCREEN_FILTER = "$SCREEN_ARG";
const DOCK_HEIGHT = $HEIGHT;
const STANDALONE_DOCK = $([[ "$STANDALONE_DOCK" -eq 1 ]] && echo "true" || echo "false");
const BACKDROP_MODE = $BACKDROP_MODE;
const BACKDROP_NAME = "$BACKDROP";
const DRY_RUN = $([[ "$DRY_RUN" -eq 1 ]] && echo "true" || echo "false");

const outLines = [];
function log(msg) { outLines.push(msg); }

function isBottomPanel(panel) {
    return String(panel.location) === "bottom" || panel.location === 4;
}

function panelMatchesScreen(panel) {
    if (SCREEN_FILTER === "all") return true;
    return Number(panel.screen) === Number(SCREEN_FILTER);
}

function parseLaunchers(rawVal) {
    if (Array.isArray(rawVal)) {
        const cleaned = [];
        for (let i = 0; i < rawVal.length; ++i) {
            const s = String(rawVal[i] || "").trim();
            if (s.length > 0 && cleaned.indexOf(s) === -1) cleaned.push(s);
        }
        return cleaned;
    }
    const str = String(rawVal || "").trim();
    if (str.length === 0) return [];
    const parts = str.split(",");
    const out = [];
    for (let i = 0; i < parts.length; ++i) {
        const s = String(parts[i] || "").trim();
        if (s.length > 0 && out.indexOf(s) === -1) out.push(s);
    }
    return out;
}

function sortWidgetsByOrder(panel) {
    const raw = panel.widgets();
    const byId = {};
    for (let i = 0; i < raw.length; ++i) {
        byId[String(raw[i].id)] = raw[i];
    }
    panel.currentConfigGroup = ["General"];
    const orderStr = String(panel.readConfig("AppletOrder", "") || "").trim();
    const ordered = [];
    const seen = {};
    if (orderStr.length > 0) {
        const ids = orderStr.split(";");
        for (let i = 0; i < ids.length; ++i) {
            const key = String(ids[i]).trim();
            if (byId[key] && !seen[key]) {
                ordered.push(byId[key]);
                seen[key] = true;
            }
        }
    }
    for (let i = 0; i < raw.length; ++i) {
        const key = String(raw[i].id);
        if (!seen[key]) {
            ordered.push(raw[i]);
            seen[key] = true;
        }
    }
    return { ordered: ordered, orderStr: orderStr };
}

const allPanels = panels();
const targetPanels = [];
for (let i = 0; i < allPanels.length; ++i) {
    const p = allPanels[i];
    if (isBottomPanel(p) && panelMatchesScreen(p)) {
        targetPanels.push(p);
    }
}

if (targetPanels.length === 0) {
    if (DRY_RUN) {
        log("No existing bottom panel found on screen filter '" + SCREEN_FILTER + "'.");
        log("Apply mode would create a floating FitContent bottom panel (height=" + DOCK_HEIGHT + ", backdrop=" + BACKDROP_NAME + ") with com.macosglass.dock.");
        print(outLines.join("\n"));
    } else {
        const screenNum = SCREEN_FILTER === "all" ? 0 : Number(SCREEN_FILTER);
        const created = new Panel("org.kde.panel");
        created.screen = screenNum;
        created.location = "bottom";
        created.height = DOCK_HEIGHT;
        try { created.floating = true; } catch (e) {}
        try { created.lengthMode = "fit"; } catch (e) {}
        try { created.opacity = "translucent"; } catch (e) {}
        try { created.hiding = "none"; } catch (e) {}
        const dockW = created.addWidget("com.macosglass.dock");
        if (dockW) {
            dockW.currentConfigGroup = ["General"];
            dockW.writeConfig("backdropMode", BACKDROP_MODE);
            dockW.writeConfig("showLaunchpad", true);
            try { dockW.reloadConfig(); } catch (e) {}
            log("=== Created Bottom Panel " + created.id + " (screen " + created.screen + ") ===");
            log("__APPLY_PANEL__|" + created.id + "|" + dockW.id);
        }
        print(outLines.join("\n"));
    }
} else {
    for (let pi = 0; pi < targetPanels.length; ++pi) {
        const panel = targetPanels[pi];
        const info = sortWidgetsByOrder(panel);
        const widgets = info.ordered;

        let importedLaunchers = [];
        let dockWidget = null;
        let hasAppGrid = false;
        const removeList = [];
        const keepList = [];

        for (let i = 0; i < widgets.length; ++i) {
            const w = widgets[i];
            const t = String(w.type);
            if (t === "com.macosglass.dock") {
                if (!dockWidget) {
                    dockWidget = w;
                    if (importedLaunchers.length === 0) {
                        w.currentConfigGroup = ["General"];
                        importedLaunchers = parseLaunchers(w.readConfig("launchers", ""));
                    }
                    keepList.push(w);
                } else {
                    removeList.push(w);
                }
            } else if (t === "org.kde.plasma.icontasks" || t === "org.kde.plasma.taskmanager") {
                w.currentConfigGroup = ["General"];
                const foundLaunchers = parseLaunchers(w.readConfig("launchers", ""));
                if (foundLaunchers.length > 0 && importedLaunchers.length === 0) {
                    importedLaunchers = foundLaunchers;
                }
                removeList.push(w);
            } else if (t === "dev.xarbit.appgrid") {
                if (STANDALONE_DOCK) {
                    removeList.push(w);
                } else {
                    hasAppGrid = true;
                    keepList.push(w);
                }
            } else {
                keepList.push(w);
            }
        }

        const wantLaunchpad = STANDALONE_DOCK || !hasAppGrid;
        const previewSample = importedLaunchers.slice(0, 5).map(function(u) {
            return String(u).replace(/^applications:/, "").replace(/\.desktop$/, "");
        });

        log("=== Bottom Panel " + panel.id + " (screen " + panel.screen + ", " + (DRY_RUN ? "DRY-RUN" : "APPLY") + ") ===");
        log("  Current AppletOrder: " + (info.orderStr.length > 0 ? info.orderStr : "(auto)"));
        log("  Preserved widgets: " + (keepList.length > 0 ? keepList.map(function(w) { return w.type + "#" + w.id; }).join(", ") : "(none)") + (dockWidget ? "" : " (+ com.macosglass.dock)"));
        if (removeList.length > 0) {
            log("  Replacing/removing: " + removeList.map(function(w) { return w.type + "#" + w.id; }).join(", "));
        }
        log("  Imported pinned launchers (" + importedLaunchers.length + "): " + (importedLaunchers.length > 0 ? previewSample.join(", ") + (importedLaunchers.length > 5 ? ", ..." : "") : "(use default app detection)"));
        log("  Dock settings: backdrop=" + BACKDROP_NAME + " (backdropMode=" + BACKDROP_MODE + "), height=" + DOCK_HEIGHT + "px, floating=true, lengthMode=fit, showLaunchpad=" + wantLaunchpad);

        if (DRY_RUN) {
            continue;
        }

        if (!dockWidget) {
            dockWidget = panel.addWidget("com.macosglass.dock");
            if (!dockWidget) {
                log("  ERROR: failed to add com.macosglass.dock (did you run ./scripts/install.sh dock?)");
                continue;
            }
            keepList.push(dockWidget);
        }

        dockWidget.currentConfigGroup = ["General"];
        dockWidget.writeConfig("backdropMode", BACKDROP_MODE);
        dockWidget.writeConfig("showLaunchpad", wantLaunchpad);
        if (importedLaunchers.length > 0) {
            dockWidget.writeConfig("launchers", importedLaunchers);
        }
        try { dockWidget.reloadConfig(); } catch (e) {}

        for (let r = 0; r < removeList.length; ++r) {
            removeList[r].remove();
        }

        panel.height = DOCK_HEIGHT;
        try { panel.floating = true; } catch (e) {}
        try { panel.lengthMode = "fit"; } catch (e) {}
        try { panel.opacity = "translucent"; } catch (e) {}
        try { panel.hiding = "none"; } catch (e) {}

        const orderedIds = keepList.map(function(w) { return w.id; }).join(";");
        log("  Planned AppletOrder: " + orderedIds);
        log("__APPLY_PANEL__|" + panel.id + "|" + orderedIds);
    }
    print(outLines.join("\n"));
}
EOF
)"

RAW_OUTPUT="$(qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$PHASE1_JS")"

APPLY_PAIRS=()
while IFS= read -r line; do
    if [[ "$line" == __APPLY_PANEL__\|* ]]; then
        APPLY_PAIRS+=("${line#__APPLY_PANEL__|}")
    elif [[ -n "$line" ]]; then
        printf '%s\n' "$line"
    fi
done <<< "$RAW_OUTPUT"

if [[ "$DRY_RUN" -eq 0 && "${#APPLY_PAIRS[@]}" -gt 0 ]]; then
    sleep 0.5

    PHASE2_JS="const TARGET_ORDERS = {"
    for pair in "${APPLY_PAIRS[@]}"; do
        pid="${pair%%|*}"
        ord="${pair#*|}"
        PHASE2_JS+=$'\n'"  \"${pid}\": \"${ord}\","
    done
    PHASE2_JS+=$'\n'"};"$'\n'"$(cat <<'EOF'
const updated = [];
const allPanels = panels();
for (let i = 0; i < allPanels.length; ++i) {
    const p = allPanels[i];
    const key = String(p.id);
    if (TARGET_ORDERS[key] !== undefined) {
        p.currentConfigGroup = ["General"];
        p.writeConfig("AppletOrder", TARGET_ORDERS[key]);
        try { p.reloadConfig(); } catch (e) {}
        updated.push("Panel " + key + " -> AppletOrder=" + TARGET_ORDERS[key]);
    }
}
print(updated.join("\n"));
EOF
)"

    PHASE2_OUTPUT="$(qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$PHASE2_JS")"
    if [[ -n "$PHASE2_OUTPUT" ]]; then
        printf '%s\n' "$PHASE2_OUTPUT"
    fi

    if command -v kwriteconfig6 >/dev/null 2>&1; then
        for pair in "${APPLY_PAIRS[@]}"; do
            pid="${pair%%|*}"
            kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --key floating 1
            kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --key panelLengthMode 1
            kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --key panelOpacity 2
            kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --group Defaults --key thickness "$HEIGHT"
        done
    fi

    restart_plasmashell_if_requested
fi

