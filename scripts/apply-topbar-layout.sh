#!/usr/bin/env bash
set -euo pipefail

MODE="3zone"
MIDDLE="weather"
MODE_SET=0
MIDDLE_SET=0
SCREEN_FILTER="all"
SPACING=0
ENSURE_TOPBAR=0
ENSURE_CONTROLCENTER=0
ENSURE_ISLAND=0
ENSURE_NOTIFICATIONS=0
ENSURE_VISUALINTELLIGENCE=0
REPLACE_APPMENU=0
REPLACE_CONTROLHUB=0
REPLACE_CLOCK=0
REMOVE_TITLEBAR=0
REMOVE_DARWINMENU=0
SYNC_TOPBAR_CONFIG=0
SOURCE_SCREEN="auto"
KEEP_OPACITY=0
HEIGHT=0
FONT_SIZE=0
PANEL_BG_MODE="keep"
DOCKED=0
DRY_RUN=0
DO_RESTORE=0
RESTORE_DIR=""
DO_RESTART=0

usage() {
    cat <<EOF
Usage: $0 [options]
Synchronize existing KDE Plasma 6 Top Panel widgets into Left / Middle / Right zones
without deleting user widgets or losing widget configurations.

Options:
  --mode <3zone|2zone>         Layout mode (default: 3zone)
                                 3zone: [Left] <Flex> [Middle] <Flex> [Right]
                                 2zone: [Left] <Flex> [Right]
  --middle <weather|clock|title|island>
                               Which widget group to center in 3zone mode
                               (default: island if com.macosglass.island is present on the panel, otherwise weather)
  --screen <all|N>             Apply to all top panels or only screen N (default: all)
  --spacing <px>               Fixed pixel spacer between Right-zone widgets (default: 0)
  --height <px>                Top panel height in pixels (24-64) and com.macosglass.topbar panelHeight
  --font-size <px>             Top bar font size in pixels (11-22) on com.macosglass.topbar
  --transparent                macOS Tahoe style: fully transparent borderless Top Bar (no panel blur/border)
  --show-bg                    Show translucent Liquid Glass bar background on Top Bar (borderless by default)
  --docked                     Disable Plasma floating mode so the Top Bar sits flush against the top edge
  --ensure-topbar              Add com.macosglass.topbar to Left zone if missing
  --ensure-controlcenter       Add com.macosglass.controlcenter to Right zone (before Clock) if missing
  --ensure-island              Add com.macosglass.island to Middle zone (auto-sets --mode 3zone --middle island unless overridden)
  --ensure-notifications       Add com.macosglass.notifications to far-right Clock corner if missing
  --ensure-visualintelligence  Add com.macosglass.visualintelligence to Right zone & bind Meta+Shift+Space on primary screen
  --replace-appmenu            Remove duplicate org.kde.plasma.appmenu on panels with com.macosglass.topbar
  --replace-controlhub         Remove duplicate Plasma.Flex.Hub / Plasma.Control.Hub on panels with Control Center
  --replace-clock              Remove duplicate clock widgets (digitalclock / clearclock / modernclock) on panels with com.macosglass.notifications
  --remove-titlebar            Remove window-title/traffic-light widgets on panels with com.macosglass.topbar
  --clean-macos                Clean macOS left bar preset (--replace-appmenu + --remove-titlebar
                               + remove duplicate org.latgardi.darwinmenu on panels with com.macosglass.topbar)
  --sync-topbar-config         Copy com.macosglass.topbar [General] settings from source screen to other screens
  --source-screen <N>          Source screen number to copy settings from (default: screen 0 or first found)
  --keep-opacity               Do not alter panel lengthMode (fill) or opacity (translucent)
  --dry-run                    Preview planned Left/Middle/Right layout with zero changes
  --restore [backup-dir]       Restore configs from backup-dir (or latest backup)
  --restart                    Restart user plasmashell after apply/restore to reload layout
  -h, --help                   Show this help message

Examples:
  $0 --dry-run
  $0 --mode 3zone --middle weather --restart
  $0 --mode 3zone --middle clock --restart
  $0 --mode 2zone --clean-macos --dry-run
  $0 --mode 2zone --clean-macos --restart
  $0 --height 38 --font-size 15 --transparent --docked --restart
  $0 --mode 2zone --ensure-topbar --clean-macos --sync-topbar-config --restart
  $0 --restore --restart
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            MODE="${2:?Missing value for --mode}"
            MODE_SET=1
            shift 2
            ;;
        --middle)
            MIDDLE="${2:?Missing value for --middle}"
            MIDDLE_SET=1
            shift 2
            ;;
        --screen)
            SCREEN_FILTER="${2:?Missing value for --screen}"
            shift 2
            ;;
        --spacing)
            SPACING="${2:?Missing value for --spacing}"
            shift 2
            ;;
        --height)
            HEIGHT="${2:?Missing value for --height}"
            shift 2
            ;;
        --font-size)
            FONT_SIZE="${2:?Missing value for --font-size}"
            shift 2
            ;;
        --transparent)
            PANEL_BG_MODE="transparent"
            shift
            ;;
        --show-bg)
            PANEL_BG_MODE="showbg"
            shift
            ;;
        --docked)
            DOCKED=1
            shift
            ;;
        --ensure-topbar)
            ENSURE_TOPBAR=1
            shift
            ;;
        --ensure-controlcenter)
            ENSURE_CONTROLCENTER=1
            shift
            ;;
        --ensure-island)
            ENSURE_ISLAND=1
            shift
            ;;
        --ensure-notifications)
            ENSURE_NOTIFICATIONS=1
            shift
            ;;
        --ensure-visualintelligence)
            ENSURE_VISUALINTELLIGENCE=1
            shift
            ;;
        --replace-appmenu)
            REPLACE_APPMENU=1
            shift
            ;;
        --replace-controlhub)
            REPLACE_CONTROLHUB=1
            shift
            ;;
        --replace-clock)
            REPLACE_CLOCK=1
            shift
            ;;
        --remove-titlebar)
            REMOVE_TITLEBAR=1
            shift
            ;;
        --clean-macos)
            REPLACE_APPMENU=1
            REMOVE_TITLEBAR=1
            REMOVE_DARWINMENU=1
            shift
            ;;
        --sync-topbar-config)
            SYNC_TOPBAR_CONFIG=1
            shift
            ;;
        --source-screen)
            SOURCE_SCREEN="${2:?Missing value for --source-screen}"
            shift 2
            ;;
        --keep-opacity)
            KEEP_OPACITY=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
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

if [[ "$ENSURE_ISLAND" -eq 1 ]]; then
    if [[ "$MIDDLE_SET" -eq 0 ]]; then
        MIDDLE="island"
    fi
    if [[ "$MODE_SET" -eq 0 ]]; then
        MODE="3zone"
    fi
fi

case "$MODE" in
    3zone|2zone) ;;
    *) echo "Error: --mode must be '3zone' or '2zone' (got '$MODE')" >&2; exit 1 ;;
esac

case "$MIDDLE" in
    weather|clock|title|island) ;;
    *) echo "Error: --middle must be 'weather', 'clock', 'title', or 'island' (got '$MIDDLE')" >&2; exit 1 ;;
esac

if [[ "$SCREEN_FILTER" != "all" ]] && ! [[ "$SCREEN_FILTER" =~ ^[0-9]+$ ]]; then
    echo "Error: --screen must be 'all' or a non-negative integer (got '$SCREEN_FILTER')" >&2
    exit 1
fi

if [[ "$SOURCE_SCREEN" != "auto" ]] && ! [[ "$SOURCE_SCREEN" =~ ^[0-9]+$ ]]; then
    echo "Error: --source-screen must be 'auto' or a non-negative integer (got '$SOURCE_SCREEN')" >&2
    exit 1
fi

if ! [[ "$SPACING" =~ ^[0-9]+$ ]]; then
    echo "Error: --spacing must be a non-negative integer (got '$SPACING')" >&2
    exit 1
fi

if ! [[ "$HEIGHT" =~ ^[0-9]+$ ]] || { [[ "$HEIGHT" -ne 0 ]] && { [[ "$HEIGHT" -lt 24 ]] || [[ "$HEIGHT" -gt 64 ]]; }; }; then
    echo "Error: --height must be an integer between 24 and 64 (got '$HEIGHT')" >&2
    exit 1
fi

if ! [[ "$FONT_SIZE" =~ ^[0-9]+$ ]] || { [[ "$FONT_SIZE" -ne 0 ]] && { [[ "$FONT_SIZE" -lt 11 ]] || [[ "$FONT_SIZE" -gt 22 ]]; }; }; then
    echo "Error: --font-size must be an integer between 11 and 22 (got '$FONT_SIZE')" >&2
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
        echo "Note: Run the following command (or re-run with --restart) for plasmashell to reload the updated panel layout:"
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

QDBUS_BIN="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"
if [[ -z "$QDBUS_BIN" ]]; then
    echo "Error: qdbus / qdbus-qt6 command not found" >&2
    exit 1
fi

if ! "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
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
const MODE = "$MODE";
const MIDDLE_TARGET = "$MIDDLE";
const MIDDLE_SET = $([[ "$MIDDLE_SET" -eq 1 ]] && echo "true" || echo "false");
const SCREEN_FILTER = "$SCREEN_FILTER";
const SPACING_PX = $SPACING;
const ENSURE_TOPBAR = $([[ "$ENSURE_TOPBAR" -eq 1 ]] && echo "true" || echo "false");
const ENSURE_CONTROLCENTER = $([[ "$ENSURE_CONTROLCENTER" -eq 1 ]] && echo "true" || echo "false");
const ENSURE_ISLAND = $([[ "$ENSURE_ISLAND" -eq 1 ]] && echo "true" || echo "false");
const ENSURE_NOTIFICATIONS = $([[ "$ENSURE_NOTIFICATIONS" -eq 1 ]] && echo "true" || echo "false");
const ENSURE_VISUALINTELLIGENCE = $([[ "$ENSURE_VISUALINTELLIGENCE" -eq 1 ]] && echo "true" || echo "false");
const REPLACE_APPMENU = $([[ "$REPLACE_APPMENU" -eq 1 ]] && echo "true" || echo "false");
const REPLACE_CONTROLHUB = $([[ "$REPLACE_CONTROLHUB" -eq 1 ]] && echo "true" || echo "false");
const REPLACE_CLOCK = $([[ "$REPLACE_CLOCK" -eq 1 ]] && echo "true" || echo "false");
const REMOVE_TITLEBAR = $([[ "$REMOVE_TITLEBAR" -eq 1 ]] && echo "true" || echo "false");
const REMOVE_DARWINMENU = $([[ "$REMOVE_DARWINMENU" -eq 1 ]] && echo "true" || echo "false");
const SYNC_TOPBAR_CONFIG = $([[ "$SYNC_TOPBAR_CONFIG" -eq 1 ]] && echo "true" || echo "false");
const SOURCE_SCREEN = "$SOURCE_SCREEN";
const KEEP_OPACITY = $([[ "$KEEP_OPACITY" -eq 1 ]] && echo "true" || echo "false");
const TARGET_HEIGHT = $HEIGHT;
const TARGET_FONT_SIZE = $FONT_SIZE;
const PANEL_BG_MODE = "$PANEL_BG_MODE";
const DOCKED = $([[ "$DOCKED" -eq 1 ]] && echo "true" || echo "false");
const DRY_RUN = $([[ "$DRY_RUN" -eq 1 ]] && echo "true" || echo "false");
EOF
)"

PHASE1_JS="$PHASE1_JS"$'\n'"$(cat <<'EOF'
const outLines = [];

function log(line) {
    outLines.push(line);
}

function isWeather(t) {
    return t === "Chaac.Complete.Weather"
        || t === "Minimal.chaac.weather"
        || t === "org.kde.plasma.weather"
        || /weather/i.test(t);
}

function isClock(t) {
    return t === "com.macosglass.notifications"
        || t === "org.kde.plasma.digitalclock"
        || t === "org.kde.plasma.clearclock"
        || t === "com.github.prayag2.modernclock"
        || /clock/i.test(t);
}

function isTitle(t) {
    return t === "com.github.antroids.application-title-bar"
        || t === "org.kde.windowtitle"
        || t === "org.kde.windowtitle.Fork"
        || /title/i.test(t);
}

function isIsland(t) {
    return t === "com.macosglass.island";
}

function isMiddleCandidate(t, target) {
    if (MODE !== "3zone") {
        return false;
    }
    if (target === "weather") {
        return isWeather(t);
    }
    if (target === "clock") {
        return isClock(t);
    }
    if (target === "title") {
        return isTitle(t);
    }
    if (target === "island") {
        return isIsland(t);
    }
    return false;
}

function leftRank(t) {
    if (t === "com.macosglass.topbar") {
        return 10;
    }
    if (t === "org.latgardi.darwinmenu"
            || t === "org.51n7.kMenu"
            || t === "org.kde.plasma.kickoff"
            || t === "org.kde.plasma.kicker") {
        return 15;
    }
    if (isTitle(t)) {
        return 20;
    }
    if (t === "org.kde.plasma.appmenu") {
        return 30;
    }
    return -1;
}

function rightRank(t) {
    if (isIsland(t)) {
        return 5;
    }
    if (isWeather(t)) {
        return 10;
    }
    if (t === "org.kde.milou"
            || t === "org.kde.plasma.krunner"
            || /search/i.test(t)) {
        return 20;
    }
    if (t === "com.macosglass.visualintelligence") {
        return 35;
    }
    if (t === "org.kde.plasma.systemtray") {
        return 40;
    }
    if (t === "com.macosglass.controlcenter"
            || t === "Plasma.Flex.Hub"
            || t === "Plasma.Control.Hub") {
        return 50;
    }
    if (isClock(t)) {
        return 60;
    }
    return 30;
}

function formatNames(entries) {
    if (entries.length === 0) {
        return "(none)";
    }
    return entries.map(function(e) {
        return e.w.type + "#" + e.w.id;
    }).join(", ");
}

const TOPBAR_CONFIG_KEYS = [
    "logoIcon",
    "customLogoIcon",
    "desktopFallbackLabel",
    "maxAppNameWidth",
    "hoverSwitchMenus",
    "showMenuIcons",
    "showMenuShortcuts",
    "shortcutStyle",
    "showAppMenuBar",
    "showFallbackMenu",
    "showFallbackNotice",
    "showPowerActions",
    "enableDesktopMenu",
    "enableTextShadow",
    "maxTopMenus",
    "showAppIcon",
    "barFontSize",
    "menuItemSpacing",
    "popupWidth",
    "filterByScreen",
    "keepLastScreenWindow",
    "dimInactiveScreen",
    "glassIntensity",
    "enablePanelGlass",
    "showPanelBackground",
    "showPanelBorder",
    "panelHeight",
    "panelOpacity",
    "menuOpacity",
    "glassTintMode"
];

const allPanels = panels();
let srcTopbarPanelId = -1;
let srcTopbarScreen = -1;
const syncedConfigEntries = [];

if (SYNC_TOPBAR_CONFIG) {
    let fallbackCandidate = null;
    let preferredCandidate = null;
    for (let i = 0; i < allPanels.length; ++i) {
        const p = allPanels[i];
        if (p.location !== "top") {
            continue;
        }
        const pw = p.widgets();
        for (let j = 0; j < pw.length; ++j) {
            if (pw[j].type === "com.macosglass.topbar") {
                const candidate = { panelId: p.id, screen: p.screen, widget: pw[j] };
                if (SOURCE_SCREEN !== "auto") {
                    if (String(p.screen) === SOURCE_SCREEN && !preferredCandidate) {
                        preferredCandidate = candidate;
                    }
                } else {
                    if (p.screen === 0 && !preferredCandidate) {
                        preferredCandidate = candidate;
                    }
                    if (!fallbackCandidate) {
                        fallbackCandidate = candidate;
                    }
                }
            }
        }
    }
    const chosen = preferredCandidate || fallbackCandidate;
    if (chosen) {
        srcTopbarPanelId = chosen.panelId;
        srcTopbarScreen = chosen.screen;
        chosen.widget.currentConfigGroup = ["General"];
        for (let k = 0; k < TOPBAR_CONFIG_KEYS.length; ++k) {
            const key = TOPBAR_CONFIG_KEYS[k];
            const val = chosen.widget.readConfig(key, "__UNSET__");
            if (String(val) !== "__UNSET__") {
                syncedConfigEntries.push({ key: key, value: val });
            }
        }
    }
}

let matchedPanels = 0;
let viShortcutBound = false;

for (let pIdx = 0; pIdx < allPanels.length; ++pIdx) {
    const panel = allPanels[pIdx];
    if (panel.location !== "top") {
        continue;
    }
    if (SCREEN_FILTER !== "all" && String(panel.screen) !== SCREEN_FILTER) {
        continue;
    }
    matchedPanels += 1;

    panel.currentConfigGroup = ["General"];
    const orderRaw = String(panel.readConfig("AppletOrder", ""));
    const orderMap = {};
    if (orderRaw.length > 0) {
        const parts = orderRaw.split(";");
        for (let i = 0; i < parts.length; ++i) {
            if (parts[i].length > 0) {
                orderMap[parts[i]] = i;
            }
        }
    }

    const widgets = panel.widgets().slice();
    widgets.sort(function(a, b) {
        const oa = orderMap[String(a.id)] !== undefined ? orderMap[String(a.id)] : 100000;
        const ob = orderMap[String(b.id)] !== undefined ? orderMap[String(b.id)] : 100000;
        if (oa !== ob) {
            return oa - ob;
        }
        return a.id - b.id;
    });

    const existingSpacers = [];
    const contentWidgets = [];
    for (let i = 0; i < widgets.length; ++i) {
        const w = widgets[i];
        if (w.type === "org.kde.plasma.panelspacer") {
            existingSpacers.push(w);
        } else {
            contentWidgets.push(w);
        }
    }

    let hasTopbar = false;
    const topbarWidgets = [];
    for (let i = 0; i < contentWidgets.length; ++i) {
        if (contentWidgets[i].type === "com.macosglass.topbar") {
            hasTopbar = true;
            topbarWidgets.push(contentWidgets[i]);
        }
    }
    if (ENSURE_TOPBAR && !hasTopbar && !DRY_RUN) {
        const addedTopbar = panel.addWidget("com.macosglass.topbar");
        if (addedTopbar) {
            contentWidgets.push(addedTopbar);
            topbarWidgets.push(addedTopbar);
            hasTopbar = true;
        }
    }

    let hasControlCenter = false;
    for (let i = 0; i < contentWidgets.length; ++i) {
        if (contentWidgets[i].type === "com.macosglass.controlcenter") {
            hasControlCenter = true;
            break;
        }
    }
    if (ENSURE_CONTROLCENTER && !hasControlCenter && !DRY_RUN) {
        const addedCC = panel.addWidget("com.macosglass.controlcenter");
        if (addedCC) {
            contentWidgets.push(addedCC);
            hasControlCenter = true;
        }
    }

    let hasIsland = false;
    for (let i = 0; i < contentWidgets.length; ++i) {
        if (isIsland(contentWidgets[i].type)) {
            hasIsland = true;
            break;
        }
    }
    if (ENSURE_ISLAND && !hasIsland && !DRY_RUN) {
        const addedIsland = panel.addWidget("com.macosglass.island");
        if (addedIsland) {
            contentWidgets.push(addedIsland);
            hasIsland = true;
        }
    }

    let hasNotifications = false;
    for (let i = 0; i < contentWidgets.length; ++i) {
        if (contentWidgets[i].type === "com.macosglass.notifications") {
            hasNotifications = true;
            break;
        }
    }
    if (ENSURE_NOTIFICATIONS && !hasNotifications && !DRY_RUN) {
        const addedNotif = panel.addWidget("com.macosglass.notifications");
        if (addedNotif) {
            contentWidgets.push(addedNotif);
            hasNotifications = true;
        }
    }

    let hasVI = false;
    let viWidget = null;
    for (let i = 0; i < contentWidgets.length; ++i) {
        if (contentWidgets[i].type === "com.macosglass.visualintelligence") {
            hasVI = true;
            viWidget = contentWidgets[i];
            break;
        }
    }
    if (ENSURE_VISUALINTELLIGENCE && !hasVI && !DRY_RUN) {
        const addedVI = panel.addWidget("com.macosglass.visualintelligence");
        if (addedVI) {
            contentWidgets.push(addedVI);
            hasVI = true;
            viWidget = addedVI;
        }
    }
    if (ENSURE_VISUALINTELLIGENCE && viWidget && !viShortcutBound && !DRY_RUN) {
        if (!viWidget.globalShortcut || String(viWidget.globalShortcut).length === 0) {
            try { viWidget.globalShortcut = "Meta+Shift+Space"; } catch (e) {}
        }
        viShortcutBound = true;
    }

    let syncSummary = "";
    if (SYNC_TOPBAR_CONFIG && (hasTopbar || ENSURE_TOPBAR) && panel.id !== srcTopbarPanelId) {
        if (srcTopbarPanelId < 0) {
            syncSummary = "No source com.macosglass.topbar found (source screen filter: " + SOURCE_SCREEN + ")";
        } else {
            const summaryPairs = syncedConfigEntries.map(function(e) {
                return e.key + "=" + String(e.value);
            });
            syncSummary = "from Panel " + srcTopbarPanelId + " (screen " + srcTopbarScreen + "): "
                + (summaryPairs.length > 0 ? summaryPairs.join(", ") : "(all defaults)");
            if (!DRY_RUN) {
                for (let tw = 0; tw < topbarWidgets.length; ++tw) {
                    const targetWidget = topbarWidgets[tw];
                    targetWidget.currentConfigGroup = ["General"];
                    for (let eIdx = 0; eIdx < syncedConfigEntries.length; ++eIdx) {
                        targetWidget.writeConfig(syncedConfigEntries[eIdx].key, syncedConfigEntries[eIdx].value);
                    }
                    try { targetWidget.reloadConfig(); } catch (e) {}
                }
            }
        }
    }

    const overrideNotes = [];
    if (TARGET_HEIGHT >= 24) {
        overrideNotes.push("height=" + TARGET_HEIGHT + "px");
    }
    if (TARGET_FONT_SIZE >= 11) {
        overrideNotes.push("fontSize=" + TARGET_FONT_SIZE + "px");
    }
    if (PANEL_BG_MODE === "transparent") {
        overrideNotes.push("backdrop=transparent-borderless");
    } else if (PANEL_BG_MODE === "showbg") {
        overrideNotes.push("backdrop=liquid-glass-borderless");
    }
    if (DOCKED) {
        overrideNotes.push("floating=false");
    }

    if (!DRY_RUN) {
        if (DOCKED) {
            try { panel.floating = false; } catch (e) {}
        }
        if (TARGET_HEIGHT >= 24) {
            try { panel.height = TARGET_HEIGHT; } catch (e) {}
        }
        for (let tw = 0; tw < topbarWidgets.length; ++tw) {
            const w = topbarWidgets[tw];
            let touched = false;
            w.currentConfigGroup = ["General"];
            if (TARGET_HEIGHT >= 24) {
                w.writeConfig("panelHeight", TARGET_HEIGHT);
                touched = true;
            }
            if (TARGET_FONT_SIZE >= 11) {
                w.writeConfig("barFontSize", TARGET_FONT_SIZE);
                touched = true;
            }
            if (PANEL_BG_MODE === "transparent") {
                w.writeConfig("enablePanelGlass", true);
                w.writeConfig("showPanelBackground", false);
                w.writeConfig("showPanelBorder", false);
                touched = true;
            } else if (PANEL_BG_MODE === "showbg") {
                w.writeConfig("enablePanelGlass", true);
                w.writeConfig("showPanelBackground", true);
                w.writeConfig("showPanelBorder", false);
                touched = true;
            }
            if (touched) {
                try { w.reloadConfig(); } catch (e) {}
            }
        }
    }

    const removedNames = [];
    for (let i = contentWidgets.length - 1; i >= 0; --i) {
        const w = contentWidgets[i];
        const removeTopbarDup = (hasTopbar || ENSURE_TOPBAR) && (
            (REPLACE_APPMENU && w.type === "org.kde.plasma.appmenu")
            || (REMOVE_TITLEBAR && isTitle(w.type))
            || (REMOVE_DARWINMENU && w.type === "org.latgardi.darwinmenu")
        );
        const removeControlDup = (hasControlCenter || ENSURE_CONTROLCENTER) && REPLACE_CONTROLHUB
            && (w.type === "Plasma.Flex.Hub" || w.type === "Plasma.Control.Hub");
        const removeClockDup = (hasNotifications || ENSURE_NOTIFICATIONS) && REPLACE_CLOCK
            && w.type !== "com.macosglass.notifications" && isClock(w.type);
        if (removeTopbarDup || removeControlDup || removeClockDup) {
            removedNames.unshift(w.type + "#" + w.id);
            if (!DRY_RUN) {
                w.remove();
            }
            contentWidgets.splice(i, 1);
        }
    }

    const effectiveMiddle = (!MIDDLE_SET && hasIsland) ? "island" : MIDDLE_TARGET;
    const leftItems = [];
    const middleItems = [];
    const rightItems = [];

    for (let i = 0; i < contentWidgets.length; ++i) {
        const w = contentWidgets[i];
        const t = w.type;
        if (isMiddleCandidate(t, effectiveMiddle)) {
            middleItems.push({ w: w, origIdx: i, rank: 0 });
            continue;
        }
        const lr = leftRank(t);
        if (lr >= 0) {
            leftItems.push({ w: w, origIdx: i, rank: lr });
            continue;
        }
        rightItems.push({ w: w, origIdx: i, rank: rightRank(t) });
    }

    leftItems.sort(function(a, b) { return (a.rank - b.rank) || (a.origIdx - b.origIdx); });
    middleItems.sort(function(a, b) { return a.origIdx - b.origIdx; });
    rightItems.sort(function(a, b) { return (a.rank - b.rank) || (a.origIdx - b.origIdx); });

    const willHaveMiddleIsland = DRY_RUN && ENSURE_ISLAND && !hasIsland && MODE === "3zone" && effectiveMiddle === "island";
    const effectiveMode = (MODE === "3zone" && (middleItems.length > 0 || willHaveMiddleIsland)) ? "3zone" : "2zone";

    log("=== Panel " + panel.id + " (screen " + panel.screen + ", " + (DRY_RUN ? "DRY-RUN" : "APPLY") + ", " + effectiveMode + ") ===");
    log("  Current AppletOrder: " + (orderRaw.length > 0 ? orderRaw : "(auto)") + " (existing spacers: " + existingSpacers.length + ")");
    if (removedNames.length > 0) {
        log("  Removing redundant widgets: " + removedNames.join(", "));
    }
    if (syncSummary.length > 0) {
        log("  Syncing topbar config " + syncSummary);
    }
    if (overrideNotes.length > 0) {
        log("  TopBar overrides: " + overrideNotes.join(", "));
    }
    log("  Left:   " + formatNames(leftItems) + ((DRY_RUN && ENSURE_TOPBAR && !hasTopbar) ? " (+ com.macosglass.topbar)" : ""));
    if (effectiveMode === "3zone") {
        log("  Middle: " + (middleItems.length > 0 ? formatNames(middleItems) : "(empty)") + (willHaveMiddleIsland ? " (+ com.macosglass.island)" : ""));
    } else if (MODE === "3zone") {
        log("  Middle: (none matching --middle=" + effectiveMiddle + "; falling back to 2zone)");
    }
    let rightAddNote = "";
    if (DRY_RUN && ENSURE_VISUALINTELLIGENCE && !hasVI) {
        rightAddNote += " (+ com.macosglass.visualintelligence)";
    }
    if (DRY_RUN && ENSURE_CONTROLCENTER && !hasControlCenter) {
        rightAddNote += " (+ com.macosglass.controlcenter)";
    }
    if (DRY_RUN && ENSURE_NOTIFICATIONS && !hasNotifications) {
        rightAddNote += " (+ com.macosglass.notifications)";
    }
    log("  Right:  " + formatNames(rightItems) + rightAddNote);

    if (DRY_RUN) {
        continue;
    }

    const flexNeeded = (effectiveMode === "3zone") ? 2 : 1;
    const fixedNeeded = (SPACING_PX > 0 && rightItems.length > 1) ? (rightItems.length - 1) : 0;
    const totalNeeded = flexNeeded + fixedNeeded;

    const pool = existingSpacers.slice();
    while (pool.length < totalNeeded) {
        const sp = panel.addWidget("org.kde.plasma.panelspacer");
        if (!sp) {
            break;
        }
        pool.push(sp);
    }

    const flexSpacers = [];
    const fixedSpacers = [];
    for (let i = 0; i < pool.length; ++i) {
        const sp = pool[i];
        if (i < flexNeeded) {
            sp.currentConfigGroup = ["General"];
            sp.writeConfig("expanding", true);
            try { sp.reloadConfig(); } catch (e) {}
            flexSpacers.push(sp);
        } else if (i < totalNeeded) {
            sp.currentConfigGroup = ["General"];
            sp.writeConfig("expanding", false);
            sp.writeConfig("length", SPACING_PX);
            try { sp.reloadConfig(); } catch (e) {}
            fixedSpacers.push(sp);
        } else {
            sp.remove();
        }
    }

    const orderedIds = [];
    for (let i = 0; i < leftItems.length; ++i) {
        orderedIds.push(leftItems[i].w.id);
    }
    if (flexSpacers.length > 0) {
        orderedIds.push(flexSpacers[0].id);
    }
    if (effectiveMode === "3zone") {
        for (let i = 0; i < middleItems.length; ++i) {
            orderedIds.push(middleItems[i].w.id);
        }
        if (flexSpacers.length > 1) {
            orderedIds.push(flexSpacers[1].id);
        }
    }
    for (let i = 0; i < rightItems.length; ++i) {
        if (i > 0 && fixedSpacers.length >= i) {
            orderedIds.push(fixedSpacers[i - 1].id);
        }
        orderedIds.push(rightItems[i].w.id);
    }

    if (!KEEP_OPACITY) {
        try { panel.lengthMode = "fill"; } catch (e) {}
        try { panel.opacity = "translucent"; } catch (e) {}
    }

    const orderStr = orderedIds.join(";");
    log("  Planned AppletOrder: " + orderStr);
    log("__APPLY_ORDER__|" + panel.id + "|" + orderStr);
}

if (matchedPanels === 0) {
    log("No matching top panels found (screen filter: " + SCREEN_FILTER + ").");
}

print(outLines.join("\n"));
EOF
)"

RAW_OUTPUT="$("$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$PHASE1_JS")"

ORDER_PAIRS=()
while IFS= read -r line; do
    if [[ "$line" == __APPLY_ORDER__\|* ]]; then
        ORDER_PAIRS+=("${line#__APPLY_ORDER__|}")
    elif [[ -n "$line" ]]; then
        printf '%s\n' "$line"
    fi
done <<< "$RAW_OUTPUT"

if [[ "$DRY_RUN" -eq 0 && "${#ORDER_PAIRS[@]}" -gt 0 ]]; then
    # Wait briefly so org.kde.panel's async appletRemoved -> save() completes before Phase 2 commits AppletOrder
    sleep 0.5

    PHASE2_JS="const TARGET_ORDERS = {"
    for pair in "${ORDER_PAIRS[@]}"; do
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

    PHASE2_OUTPUT="$("$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$PHASE2_JS")"
    if [[ -n "$PHASE2_OUTPUT" ]]; then
        printf '%s\n' "$PHASE2_OUTPUT"
    fi

    if [[ "$KEEP_OPACITY" -eq 0 ]] && command -v kwriteconfig6 >/dev/null 2>&1; then
        for pair in "${ORDER_PAIRS[@]}"; do
            pid="${pair%%|*}"
            kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --key panelOpacity 2
            kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --key panelLengthMode 0
        done
    fi

    if command -v kwriteconfig6 >/dev/null 2>&1 && { [[ "$DOCKED" -eq 1 ]] || [[ "$HEIGHT" -ge 24 ]]; }; then
        for pair in "${ORDER_PAIRS[@]}"; do
            pid="${pair%%|*}"
            if [[ "$DOCKED" -eq 1 ]]; then
                kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --key floating 0
            fi
            if [[ "$HEIGHT" -ge 24 ]]; then
                kwriteconfig6 --file "$CONFIG_DIR/plasmashellrc" --group PlasmaViews --group "Panel $pid" --group Defaults --key thickness "$HEIGHT"
            fi
        done
    fi

    restart_plasmashell_if_requested
fi
