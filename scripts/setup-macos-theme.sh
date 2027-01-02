#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS_DIR="$REPO_ROOT/public"

MODE="dark"
STYLE="auto"
CURSOR="auto"
DRY_RUN=0
VERBOSE=0
NO_BACKUP=0
NO_WALLPAPER=0
NO_FONTS=0
NO_KWIN_EFFECTS=0
NO_FIX_DOLPHIN=0
WITH_PACKAGES=0
WITH_BOOT_THEMES=0
DO_RESTORE=0
RESTORE_DIR=""

TOTAL_STEPS=9

usage() {
    cat <<EOF
Usage: $0 [options]
Install and apply the macOS Sequoia / Tahoe visual theme bundle in user-space
(Color Schemes, Application Style, Plasma Style, Window Decorations, Icons, Pointers, Fonts, GTK, Kvantum, Wallpaper).

Options:
  --mode <dark|light>          Theme appearance mode (default: dark)
  --style <auto|darkly|kvantum|breeze>
                               Qt/KDE Application Style (default: auto -> Darkly -> Kvantum -> Breeze)
  --cursor <auto|mactahoe|whitesur>
                               Mouse pointer theme (default: auto -> MacTahoe -> WhiteSur-cursors)
  --switch <dark|light|toggle> Fast live Light/Dark mode switch (delegates to switch-theme.sh)
  --dry-run                    Preview every theme step without modifying files or Plasma
  --verbose                    Show detailed extraction and tool output instead of quiet mode
  --no-backup                  Skip creating a theme-* config backup (used by install-suite.sh)
  --no-wallpaper               Skip extracting/applying Plasma-Tahoe wallpaper
  --no-fonts                   Skip installing SF Pro / Nerd fonts into XDG_DATA_HOME/fonts
  --no-kwin-effects            Skip installing macOS KWin scripts/effects from archive
  --no-fix-dolphin             Skip running fix-dolphin-background.sh
  --with-packages              Opt-in: install missing Fedora KDE 42-45 RPMs (kvantum, qt6-qttools, darkly, unzip, sassc, dconf) via sudo dnf
  --with-boot-themes           Opt-in: install SDDM & Plymouth boot themes into /usr/share via sudo
  --restore [backup-dir]       Restore theme configs from latest (or given) theme-* backup
  -h, --help                   Show this help message

Examples:
  $0 --dry-run
  $0 --mode dark --style auto
  $0 --mode light --style kvantum
  $0 --restore
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            MODE="${2:?Missing value for --mode}"
            shift 2
            ;;
        --style)
            STYLE="${2:?Missing value for --style}"
            shift 2
            ;;
        --cursor)
            CURSOR="${2:?Missing value for --cursor}"
            shift 2
            ;;
        --switch)
            exec "$SCRIPT_DIR/switch-theme.sh" "${2:?Missing value for --switch}"
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --verbose)
            VERBOSE=1
            shift
            ;;
        --no-backup)
            NO_BACKUP=1
            shift
            ;;
        --no-wallpaper)
            NO_WALLPAPER=1
            shift
            ;;
        --no-fonts)
            NO_FONTS=1
            shift
            ;;
        --no-kwin-effects)
            NO_KWIN_EFFECTS=1
            shift
            ;;
        --no-fix-dolphin)
            NO_FIX_DOLPHIN=1
            shift
            ;;
        --with-packages)
            WITH_PACKAGES=1
            shift
            ;;
        --with-boot-themes)
            WITH_BOOT_THEMES=1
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

case "${MODE,,}" in
    dark|light) MODE="${MODE,,}" ;;
    *)
        echo "Error: --mode must be 'dark' or 'light' (got '$MODE')" >&2
        exit 1
        ;;
esac

case "${STYLE,,}" in
    auto|darkly|kvantum|breeze) STYLE="${STYLE,,}" ;;
    *)
        echo "Error: --style must be auto, darkly, kvantum, or breeze (got '$STYLE')" >&2
        exit 1
        ;;
esac

case "${CURSOR,,}" in
    auto|mactahoe|whitesur) CURSOR="${CURSOR,,}" ;;
    *)
        echo "Error: --cursor must be auto, mactahoe, or whitesur (got '$CURSOR')" >&2
        exit 1
        ;;
esac

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
THEMES_DIR="$HOME/.themes"
USER_ICONS_DIR="$HOME/.icons"
BACKUP_BASE="$DATA_DIR/macos-plasma-suite/backups"
QDBUS_BIN="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"

detect_fedora_release() {
    local rel=""
    if command -v rpm >/dev/null 2>&1; then
        rel="$(rpm -E '%{fedora}' 2>/dev/null || true)"
        if [[ "$rel" =~ ^[0-9]+$ ]]; then
            echo "$rel"
            return 0
        fi
    fi
    if [[ -r /etc/os-release ]]; then
        local os_id="" os_like="" ver_id=""
        os_id="$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"' | head -n 1)"
        os_like="$(sed -n 's/^ID_LIKE=//p' /etc/os-release | tr -d '"' | head -n 1)"
        ver_id="$(sed -n 's/^VERSION_ID=//p' /etc/os-release | tr -d '"' | head -n 1)"
        if [[ ( "$os_id" == "fedora" || "$os_like" == *fedora* ) && "$ver_id" =~ ^[0-9]+$ ]]; then
            echo "$ver_id"
            return 0
        fi
    fi
    echo ""
}

resolve_aurorae_library() {
    # Plasma 6.4-6.8 (Fedora 42 updates - 45) ships org.kde.kwin.aurorae.v2; Plasma 6.3 (early Fedora 42) uses org.kde.kwin.aurorae
    local libdir
    for libdir in /usr/lib64/qt6/plugins/org.kde.kdecoration3 /usr/lib/qt6/plugins/org.kde.kdecoration3; do
        if [[ -f "$libdir/org.kde.kwin.aurorae.v2.so" ]]; then
            echo "org.kde.kwin.aurorae.v2"
            return 0
        fi
    done
    for libdir in /usr/lib64/qt6/plugins/org.kde.kdecoration3 /usr/lib/qt6/plugins/org.kde.kdecoration3; do
        if [[ -f "$libdir/org.kde.kwin.aurorae.so" ]]; then
            echo "org.kde.kwin.aurorae"
            return 0
        fi
    done
    echo "org.kde.kwin.aurorae.v2"
}

step() {
    local idx="$1"
    local total="$2"
    local title="$3"
    printf '==> [%s/%s] %s\n' "$idx" "$total" "$title"
}

info() {
    printf '  - %s\n' "$*"
}

ok() {
    printf '  [ok] %s\n' "$*"
}

warn() {
    printf '  [warn] %s\n' "$*" >&2
}

run_quiet() {
    if [[ "$VERBOSE" -eq 1 ]]; then
        "$@"
        return $?
    fi
    local err_file rc=0
    err_file="$(mktemp)"
    if "$@" >/dev/null 2>"$err_file"; then
        rm -f "$err_file"
        return 0
    else
        rc=$?
        if [[ -s "$err_file" ]]; then
            cat "$err_file" >&2
        fi
        rm -f "$err_file"
        return "$rc"
    fi
}

reconfigure_kwin_if_reachable() {
    if [[ -n "$QDBUS_BIN" ]] && "$QDBUS_BIN" org.kde.KWin /KWin org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
        "$QDBUS_BIN" org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
    fi
}

THEME_CONFIG_FILES=(
    "kdeglobals"
    "plasmarc"
    "kcminputrc"
    "kwinrc"
    "darklyrc"
    "Kvantum/kvantum.kvconfig"
    "gtk-3.0/settings.ini"
    "gtk-4.0/settings.ini"
    "xsettingsd/xsettingsd.conf"
)

if [[ "$DO_RESTORE" -eq 1 ]]; then
    if [[ -z "$RESTORE_DIR" ]]; then
        if [[ ! -d "$BACKUP_BASE" ]]; then
            echo "Error: No backup directory found at $BACKUP_BASE" >&2
            exit 1
        fi
        RESTORE_DIR="$(find "$BACKUP_BASE" -mindepth 1 -maxdepth 1 -type d -name 'theme-*' | sort | tail -n 1)"
        if [[ -z "$RESTORE_DIR" ]]; then
            RESTORE_DIR="$(find "$BACKUP_BASE" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1)"
        fi
    fi

    if [[ -z "$RESTORE_DIR" || ! -d "$RESTORE_DIR" ]]; then
        echo "Error: Backup directory not found: ${RESTORE_DIR:-<none>}" >&2
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        info "[DRY-RUN] Would restore theme configs into $CONFIG_DIR from $RESTORE_DIR"
        exit 0
    fi

    restored=0
    for rel in "${THEME_CONFIG_FILES[@]}"; do
        if [[ -f "$RESTORE_DIR/$rel" ]]; then
            mkdir -p "$CONFIG_DIR/$(dirname "$rel")"
            cp -a "$RESTORE_DIR/$rel" "$CONFIG_DIR/$rel"
            ok "Restored $CONFIG_DIR/$rel"
            restored=$((restored + 1))
        fi
    done

    if [[ "$restored" -eq 0 ]]; then
        echo "Error: No theme config backups found inside $RESTORE_DIR" >&2
        exit 1
    fi

    reconfigure_kwin_if_reachable
    ok "Theme config restore completed from $RESTORE_DIR"
    exit 0
fi

resolve_widget_style() {
    local has_darkly=0 has_kvantum=0
    if [[ -f /usr/lib64/qt6/plugins/styles/darkly6.so || -f /usr/lib/qt6/plugins/styles/darkly6.so ]]; then
        has_darkly=1
    fi
    if [[ -f /usr/lib64/qt6/plugins/styles/libkvantum.so || -f /usr/lib/qt6/plugins/styles/libkvantum.so ]]; then
        has_kvantum=1
    fi

    case "$STYLE" in
        darkly)
            if [[ "$has_darkly" -eq 1 ]]; then
                echo "Darkly"
            else
                warn "Darkly Qt6 plugin not installed; falling back to Kvantum/Breeze (use --with-packages on Fedora to install Darkly)."
                [[ "$has_kvantum" -eq 1 ]] && echo "kvantum" || echo "Breeze"
            fi
            ;;
        kvantum)
            if [[ "$has_kvantum" -eq 1 ]]; then
                echo "kvantum"
            else
                warn "Kvantum Qt6 plugin not installed; falling back to Darkly/Breeze."
                [[ "$has_darkly" -eq 1 ]] && echo "Darkly" || echo "Breeze"
            fi
            ;;
        breeze)
            echo "Breeze"
            ;;
        auto)
            if [[ "$has_darkly" -eq 1 ]]; then
                echo "Darkly"
            elif [[ "$has_kvantum" -eq 1 ]]; then
                echo "kvantum"
            else
                echo "Breeze"
            fi
            ;;
    esac
}

TARGET_WIDGET_STYLE="$(resolve_widget_style)"

if [[ "$MODE" == "dark" ]]; then
    TARGET_ICON_THEME="MacTahoe-dark"
    TARGET_GTK_THEME="MacTahoe-Dark"
    TARGET_KV_THEME="MacSequoiaDark"
    TARGET_COLOR_SCHEME="MacSequoiaDark"
    FALLBACK_COLOR_SCHEME="BreezeDark"
    TARGET_PLASMA_THEME="MacSequoia-Dark"
    FALLBACK_PLASMA_THEME="breeze-dark"
    TARGET_AURORAE_THEME="__aurorae__svg__MacSequoia-Dark"
    TARGET_LAF_PACKAGE="com.github.vinceliuice.MacSequoia-Dark"
    FALLBACK_LAF_PACKAGE="org.kde.breezedark.desktop"
    GTK_PREFER_DARK="1"
    WALLPAPER_REL="Plasma-Tahoe/contents/images_dark/3840x2160.jpg"
else
    TARGET_ICON_THEME="MacTahoe-light"
    TARGET_GTK_THEME="MacTahoe-Light"
    TARGET_KV_THEME="MacSequoia"
    TARGET_COLOR_SCHEME="MacSequoiaLight"
    FALLBACK_COLOR_SCHEME="BreezeLight"
    TARGET_PLASMA_THEME="MacSequoia-Light"
    FALLBACK_PLASMA_THEME="breeze-light"
    TARGET_AURORAE_THEME="__aurorae__svg__MacSequoia-Light"
    TARGET_LAF_PACKAGE="com.github.vinceliuice.MacSequoia-Light"
    FALLBACK_LAF_PACKAGE="org.kde.breeze.desktop"
    GTK_PREFER_DARK="0"
    WALLPAPER_REL="Plasma-Tahoe/contents/images/3840x2160.jpg"
fi

resolve_cursor_theme() {
    case "$CURSOR" in
        whitesur)
            echo "WhiteSur-cursors"
            ;;
        mactahoe)
            echo "$TARGET_ICON_THEME"
            ;;
        auto)
            if [[ -f "$ASSETS_DIR/plasma6macos-icons.zip" ]]; then
                if unzip -Z1 "$ASSETS_DIR/plasma6macos-icons.zip" 2>/dev/null | grep -F "${TARGET_ICON_THEME}/cursors/" >/dev/null; then
                    echo "$TARGET_ICON_THEME"
                    return 0
                fi
            fi
            if [[ -d "$DATA_DIR/icons/$TARGET_ICON_THEME/cursors" ]]; then
                echo "$TARGET_ICON_THEME"
            else
                echo "WhiteSur-cursors"
            fi
            ;;
    esac
}

TARGET_CURSOR_THEME="$(resolve_cursor_theme)"

# [1/9] Preflight & Backup
step 1 "$TOTAL_STEPS" "Preflight checks & theme config backup"
missing_cmds=()
for cmd in unzip kwriteconfig6; do
    command -v "$cmd" >/dev/null 2>&1 || missing_cmds+=("$cmd")
done
if [[ "${#missing_cmds[@]}" -gt 0 ]]; then
    echo "Error: Missing required command(s): ${missing_cmds[*]}" >&2
    exit 1
fi

if [[ ! -d "$ASSETS_DIR" ]]; then
    echo "Error: Theme assets directory not found at $ASSETS_DIR" >&2
    exit 1
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
    info "[DRY-RUN] Mode=$MODE, Application Style=$TARGET_WIDGET_STYLE, Icons=$TARGET_ICON_THEME, Cursor=$TARGET_CURSOR_THEME"
    if [[ "$NO_BACKUP" -eq 0 ]]; then
        info "[DRY-RUN] Would back up existing theme configs into $BACKUP_BASE/theme-<timestamp>/"
    else
        info "Backup handled externally (--no-backup)"
    fi
else
    mkdir -p "$CONFIG_DIR" "$DATA_DIR" "$THEMES_DIR" "$USER_ICONS_DIR"
    if [[ "$NO_BACKUP" -eq 0 ]]; then
        THEME_BACKUP_DIR="$BACKUP_BASE/theme-$(date +%Y%m%d-%H%M%S)"
        mkdir -p "$THEME_BACKUP_DIR"
        for rel in "${THEME_CONFIG_FILES[@]}"; do
            if [[ -f "$CONFIG_DIR/$rel" ]]; then
                mkdir -p "$THEME_BACKUP_DIR/$(dirname "$rel")"
                cp -a "$CONFIG_DIR/$rel" "$THEME_BACKUP_DIR/$rel"
            fi
        done
        ok "Theme backup created: $THEME_BACKUP_DIR"
        info "Restore anytime: $0 --restore \"$THEME_BACKUP_DIR\""
    else
        ok "Preflight passed (backup delegated to suite)"
    fi
fi

# [2/9] Plasma Theme, Color Schemes & Aurorae Window Decorations
step 2 "$TOTAL_STEPS" "Plasma theme, color schemes & window decorations"
PLASMA_THEME_ZIP="$ASSETS_DIR/plasma6macos-plasma-theme.zip"
if [[ ! -f "$PLASMA_THEME_ZIP" ]]; then
    warn "Archive not found: $PLASMA_THEME_ZIP (will fall back to Breeze Dark/Light if MacSequoia is absent)"
elif [[ "$DRY_RUN" -eq 1 ]]; then
    info "[DRY-RUN] Would extract $(basename "$PLASMA_THEME_ZIP") into $DATA_DIR/"
else
    run_quiet unzip -oq "$PLASMA_THEME_ZIP" -d "$DATA_DIR"
    # Ensure Plasma desktoptheme colors match MacSequoiaDark/Light so monochrome KSvg tray icons always tint cleanly
    if [[ -f "$DATA_DIR/color-schemes/MacSequoiaDark.colors" && -d "$DATA_DIR/plasma/desktoptheme/MacSequoia-Dark" && ! -f "$DATA_DIR/plasma/desktoptheme/MacSequoia-Dark/colors" ]]; then
        cp -a "$DATA_DIR/color-schemes/MacSequoiaDark.colors" "$DATA_DIR/plasma/desktoptheme/MacSequoia-Dark/colors"
    fi
    if [[ -f "$DATA_DIR/color-schemes/MacSequoiaLight.colors" && -d "$DATA_DIR/plasma/desktoptheme/MacSequoia-Light" && ! -f "$DATA_DIR/plasma/desktoptheme/MacSequoia-Light/colors" ]]; then
        cp -a "$DATA_DIR/color-schemes/MacSequoiaLight.colors" "$DATA_DIR/plasma/desktoptheme/MacSequoia-Light/colors"
    fi
    ok "Installed MacSequoia Color Schemes, Aurorae decorations & Plasma styles into $DATA_DIR"
fi

# [3/9] Icons & Cursors
step 3 "$TOTAL_STEPS" "macOS icons & pointer themes"
ICONS_ZIP="$ASSETS_DIR/plasma6macos-icons.zip"
CURSORS_ZIP="$ASSETS_DIR/plasma6macos-cursors.zip"
if [[ "$DRY_RUN" -eq 1 ]]; then
    [[ -f "$ICONS_ZIP" ]] && info "[DRY-RUN] Would extract $(basename "$ICONS_ZIP") into $DATA_DIR/icons/"
    [[ -f "$CURSORS_ZIP" ]] && info "[DRY-RUN] Would extract $(basename "$CURSORS_ZIP") into $DATA_DIR/icons/ & $USER_ICONS_DIR/"
else
    if [[ -f "$ICONS_ZIP" ]]; then
        mkdir -p "$DATA_DIR/icons"
        run_quiet unzip -oq "$ICONS_ZIP" -d "$DATA_DIR/icons"
        ok "Installed MacTahoe icon themes into $DATA_DIR/icons"
    else
        warn "Archive not found: $ICONS_ZIP"
    fi
    if [[ -f "$CURSORS_ZIP" ]]; then
        mkdir -p "$DATA_DIR/icons" "$USER_ICONS_DIR"
        run_quiet unzip -oq "$CURSORS_ZIP" -d "$DATA_DIR/icons"
        run_quiet unzip -oq "$CURSORS_ZIP" -d "$USER_ICONS_DIR"
        ok "Installed WhiteSur pointer theme into $DATA_DIR/icons & $USER_ICONS_DIR"
    else
        warn "Archive not found: $CURSORS_ZIP"
    fi
fi

# [4/9] Fonts
step 4 "$TOTAL_STEPS" "macOS fonts (SF Pro Display & monospace)"
FONTS_ZIP="$ASSETS_DIR/plasma6macos-fonts.zip"
if [[ "$NO_FONTS" -eq 1 ]]; then
    info "Skipped (--no-fonts)"
elif [[ ! -f "$FONTS_ZIP" ]]; then
    warn "Archive not found: $FONTS_ZIP"
elif [[ "$DRY_RUN" -eq 1 ]]; then
    info "[DRY-RUN] Would extract $(basename "$FONTS_ZIP") into $DATA_DIR/fonts/ and run fc-cache"
else
    mkdir -p "$DATA_DIR/fonts"
    run_quiet unzip -oq "$FONTS_ZIP" -d "$DATA_DIR/fonts"
    if command -v fc-cache >/dev/null 2>&1; then
        run_quiet fc-cache -f "$DATA_DIR/fonts" || true
    fi
    ok "Installed macOS fonts into $DATA_DIR/fonts"
fi

# [5/9] GTK, Kvantum & Darkly configs
step 5 "$TOTAL_STEPS" "GTK 2/3/4 themes, Kvantum & Darkly style presets"
GTK_ZIP="$ASSETS_DIR/plasma6macos-gtk-theme.zip"
KV_ZIP="$ASSETS_DIR/plasma6macos-kvantum-config.zip"
KDE_CFG_ZIP="$ASSETS_DIR/plasma6macos-kde-config.zip"

if [[ "$DRY_RUN" -eq 1 ]]; then
    [[ -f "$GTK_ZIP" ]] && info "[DRY-RUN] Would install $TARGET_GTK_THEME GTK theme and write gtk-3.0/gtk-4.0 settings.ini"
    [[ -f "$KV_ZIP" ]] && info "[DRY-RUN] Would install Kvantum themes and select '$TARGET_KV_THEME'"
    [[ -f "$KDE_CFG_ZIP" ]] && info "[DRY-RUN] Would extract darklyrc preset (without touching appletsrc/plasmashellrc)"
else
    if [[ -f "$GTK_ZIP" ]]; then
        mkdir -p "$THEMES_DIR" "$CONFIG_DIR/gtk-3.0" "$CONFIG_DIR/gtk-4.0"
        run_quiet unzip -oq "$GTK_ZIP" -d "$THEMES_DIR"
        if [[ -d "$THEMES_DIR/$TARGET_GTK_THEME/gtk-4.0" ]]; then
            for asset in assets gtk.css gtk-dark.css; do
                if [[ -e "$THEMES_DIR/$TARGET_GTK_THEME/gtk-4.0/$asset" ]]; then
                    rm -rf "$CONFIG_DIR/gtk-4.0/$asset"
                    ln -s "$THEMES_DIR/$TARGET_GTK_THEME/gtk-4.0/$asset" "$CONFIG_DIR/gtk-4.0/$asset"
                fi
            done
        fi
        for gtk_ver in gtk-3.0 gtk-4.0; do
            cat > "$CONFIG_DIR/$gtk_ver/settings.ini" <<EOF
[Settings]
gtk-theme-name=$TARGET_GTK_THEME
gtk-icon-theme-name=$TARGET_ICON_THEME
gtk-cursor-theme-name=$TARGET_CURSOR_THEME
gtk-cursor-theme-size=24
gtk-font-name=SF Pro Display 10
gtk-application-prefer-dark-theme=$GTK_PREFER_DARK
EOF
        done
        ok "Configured GTK 3/4 theme ($TARGET_GTK_THEME)"
    else
        warn "Archive not found: $GTK_ZIP"
    fi

    if [[ -f "$KV_ZIP" ]]; then
        mkdir -p "$CONFIG_DIR/Kvantum"
        run_quiet unzip -oq "$KV_ZIP" -d "$CONFIG_DIR/Kvantum"
        kwriteconfig6 --file "$CONFIG_DIR/Kvantum/kvantum.kvconfig" --group General --key theme "$TARGET_KV_THEME"
        ok "Configured Kvantum theme ($TARGET_KV_THEME)"
    else
        warn "Archive not found: $KV_ZIP"
    fi

    if [[ -f "$KDE_CFG_ZIP" ]] && unzip -Z1 "$KDE_CFG_ZIP" 2>/dev/null | grep -Fx 'darklyrc' >/dev/null; then
        run_quiet unzip -oq "$KDE_CFG_ZIP" darklyrc -d "$CONFIG_DIR"
        ok "Applied Darkly preset into $CONFIG_DIR/darklyrc"
    fi
fi

# [6/9] Wallpaper & KWin effects
step 6 "$TOTAL_STEPS" "Plasma-Tahoe wallpaper & KWin scripts/effects"
WALL_ZIP="$ASSETS_DIR/plasma6macos-wallpapers.zip"
KWIN_ZIP="$ASSETS_DIR/plasma6macos-kwin-effect.zip"

if [[ "$DRY_RUN" -eq 1 ]]; then
    [[ "$NO_WALLPAPER" -eq 0 && -f "$WALL_ZIP" ]] && info "[DRY-RUN] Would install Plasma-Tahoe wallpaper into $DATA_DIR/wallpapers/Plasma-Tahoe"
    [[ "$NO_KWIN_EFFECTS" -eq 0 && -f "$KWIN_ZIP" ]] && info "[DRY-RUN] Would extract KWin scripts/effects into $DATA_DIR/kwin"
else
    if [[ "$NO_WALLPAPER" -eq 0 && -f "$WALL_ZIP" ]]; then
        wall_stage="$(mktemp -d)"
        run_quiet unzip -oq "$WALL_ZIP" -d "$wall_stage"
        if [[ -d "$wall_stage/usr/share/wallpapers/Plasma-Tahoe" ]]; then
            mkdir -p "$DATA_DIR/wallpapers"
            rm -rf "$DATA_DIR/wallpapers/Plasma-Tahoe"
            mv "$wall_stage/usr/share/wallpapers/Plasma-Tahoe" "$DATA_DIR/wallpapers/Plasma-Tahoe"
            ok "Installed Plasma-Tahoe wallpaper into $DATA_DIR/wallpapers/Plasma-Tahoe"
        fi
        rm -rf "$wall_stage"
    fi

    if [[ "$NO_KWIN_EFFECTS" -eq 0 && -f "$KWIN_ZIP" ]]; then
        run_quiet unzip -oq "$KWIN_ZIP" 'kwin/*' -d "$DATA_DIR"
        ok "Installed macOS KWin scripts & effects into $DATA_DIR/kwin"
    fi
fi

# [7/9] Apply Colors, Application Style, Plasma Style, Icons, Pointers, Fonts, Decorations & Wallpaper
step 7 "$TOTAL_STEPS" "Applying KDE Colors, Style, Icons, Pointers & Window Decorations"

ACTIVE_COLOR_SCHEME="$FALLBACK_COLOR_SCHEME"
if [[ -f "$DATA_DIR/color-schemes/${TARGET_COLOR_SCHEME}.colors" || -f "/usr/share/color-schemes/${TARGET_COLOR_SCHEME}.colors" ]]; then
    ACTIVE_COLOR_SCHEME="$TARGET_COLOR_SCHEME"
fi

ACTIVE_PLASMA_THEME="$FALLBACK_PLASMA_THEME"
if [[ -d "$DATA_DIR/plasma/desktoptheme/${TARGET_PLASMA_THEME}" || -d "/usr/share/plasma/desktoptheme/${TARGET_PLASMA_THEME}" ]]; then
    ACTIVE_PLASMA_THEME="$TARGET_PLASMA_THEME"
fi

ACTIVE_LAF_PACKAGE="$FALLBACK_LAF_PACKAGE"
if [[ -d "$DATA_DIR/plasma/look-and-feel/${TARGET_LAF_PACKAGE}" || -d "/usr/share/plasma/look-and-feel/${TARGET_LAF_PACKAGE}" ]]; then
    ACTIVE_LAF_PACKAGE="$TARGET_LAF_PACKAGE"
fi

HAS_SF_PRO=0
if [[ -d "$DATA_DIR/fonts" ]] && find "$DATA_DIR/fonts" -maxdepth 2 -iname 'SF-Pro*' | grep -E '.' >/dev/null; then
    HAS_SF_PRO=1
fi

HAS_AURORAE=0
AURORAE_DIR_NAME="${TARGET_AURORAE_THEME#__aurorae__svg__}"
if [[ -d "$DATA_DIR/aurorae/themes/$AURORAE_DIR_NAME" || -d "/usr/share/aurorae/themes/$AURORAE_DIR_NAME" ]]; then
    HAS_AURORAE=1
fi

WALLPAPER_IMG="$DATA_DIR/wallpapers/$WALLPAPER_REL"

if [[ "$DRY_RUN" -eq 1 ]]; then
    info "[DRY-RUN] ColorScheme=$TARGET_COLOR_SCHEME, PlasmaStyle=$TARGET_PLASMA_THEME, WidgetStyle=$TARGET_WIDGET_STYLE"
    info "[DRY-RUN] Icons=$TARGET_ICON_THEME, Cursor=$TARGET_CURSOR_THEME, ButtonsOnLeft=XIA"
else
    # Locate the exact .colors file and write full [Colors:*] / [ColorEffects:*] groups into kdeglobals
    COLOR_SCHEME_FILE=""
    for candidate_colors in "$DATA_DIR/color-schemes/${ACTIVE_COLOR_SCHEME}.colors" "/usr/share/color-schemes/${ACTIVE_COLOR_SCHEME}.colors"; do
        if [[ -f "$candidate_colors" ]]; then
            COLOR_SCHEME_FILE="$candidate_colors"
            break
        fi
    done

    if command -v plasma-apply-colorscheme >/dev/null 2>&1; then
        run_quiet plasma-apply-colorscheme "$ACTIVE_COLOR_SCHEME" || true
    fi
    if [[ -n "$COLOR_SCHEME_FILE" ]] && command -v python3 >/dev/null 2>&1; then
        python3 - "$COLOR_SCHEME_FILE" "$CONFIG_DIR/kdeglobals" <<'PY'
import configparser, os, sys

scheme_path, kdeglobals_path = sys.argv[1], sys.argv[2]
src = configparser.RawConfigParser()
src.optionxform = str
src.read(scheme_path, encoding="utf-8")

dst = configparser.RawConfigParser()
dst.optionxform = str
if os.path.exists(kdeglobals_path):
    dst.read(kdeglobals_path, encoding="utf-8")

for sec in src.sections():
    if sec.startswith("Colors:") or sec.startswith("ColorEffects:") or sec == "WM":
        if not dst.has_section(sec):
            dst.add_section(sec)
        for k, v in src.items(sec):
            dst.set(sec, k, v)

with open(kdeglobals_path, "w", encoding="utf-8") as fh:
    dst.write(fh, space_around_delimiters=False)
PY
    fi

    if command -v plasma-apply-desktoptheme >/dev/null 2>&1; then
        run_quiet plasma-apply-desktoptheme "$ACTIVE_PLASMA_THEME" || true
    fi
    if command -v plasma-apply-cursortheme >/dev/null 2>&1; then
        run_quiet plasma-apply-cursortheme "$TARGET_CURSOR_THEME" || true
    fi

    kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group General --key ColorScheme "$ACTIVE_COLOR_SCHEME"
    kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group Icons --key Theme "$TARGET_ICON_THEME"
    kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group KDE --key widgetStyle "$TARGET_WIDGET_STYLE"
    kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group KDE --key LookAndFeelPackage "$ACTIVE_LAF_PACKAGE"
    kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group KDE --key contrast 3
    kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group KDE --key frameContrast 0.2

    if [[ "$HAS_SF_PRO" -eq 1 ]]; then
        kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group General --key font "SF Pro Display,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
        kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group General --key menuFont "SF Pro Display,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
        kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group General --key toolBarFont "SF Pro Display,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
        kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group General --key smallestReadableFont "SF Pro Display,8,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
        kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group General --key fixed "FiraCode Nerd Font Mono,10,-1,5,450,0,0,0,0,0,0,0,0,0,0,1"
        kwriteconfig6 --file "$CONFIG_DIR/kdeglobals" --group WM --key activeFont "SF Pro Display,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
    fi

    kwriteconfig6 --file "$CONFIG_DIR/plasmarc" --group Theme --key name "$ACTIVE_PLASMA_THEME"
    kwriteconfig6 --file "$CONFIG_DIR/kcminputrc" --group Mouse --key cursorTheme "$TARGET_CURSOR_THEME"
    kwriteconfig6 --file "$CONFIG_DIR/kcminputrc" --group Mouse --key cursorSize 24

    # Window decoration (macOS left traffic lights + blur)
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group org.kde.kdecoration2 --key ButtonsOnLeft "XIA"
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group org.kde.kdecoration2 --key ButtonsOnRight ""
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group org.kde.kdecoration2 --key BorderSize "Normal"
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group org.kde.kdecoration2 --key BorderSizeAuto false
    if [[ "$HAS_AURORAE" -eq 1 ]]; then
        AURORAE_LIBRARY="$(resolve_aurorae_library)"
        kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group org.kde.kdecoration2 --key library "$AURORAE_LIBRARY"
        kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group org.kde.kdecoration2 --key theme "$TARGET_AURORAE_THEME"
    fi
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group Plugins --key blurEnabled true
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group Plugins --key contrastEnabled true
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group Plugins --key magiclampEnabled true
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group Effect-blur --key BlurStrength 11
    kwriteconfig6 --file "$CONFIG_DIR/kwinrc" --group Effect-blur --key NoiseStrength 2

    if [[ "$NO_WALLPAPER" -eq 0 && -f "$WALLPAPER_IMG" ]] && [[ -n "$QDBUS_BIN" ]] \
        && "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
        applied_wall=0
        if command -v plasma-apply-wallpaperimage >/dev/null 2>&1; then
            if run_quiet plasma-apply-wallpaperimage "$WALLPAPER_IMG"; then
                applied_wall=1
            fi
        fi
        if [[ "$applied_wall" -eq 0 ]]; then
            WALL_JS=$(cat <<EOF
const ds = desktops();
for (let i = 0; i < ds.length; ++i) {
    ds[i].wallpaperPlugin = "org.kde.image";
    ds[i].currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    ds[i].writeConfig("Image", "file://$WALLPAPER_IMG");
    try { ds[i].reloadConfig(); } catch (e) {}
}
EOF
)
            "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$WALL_JS" >/dev/null 2>&1 || true
        fi
        ok "Applied Plasma-Tahoe wallpaper ($MODE)"
    fi

    ok "Applied Colors=$ACTIVE_COLOR_SCHEME, Style=$TARGET_WIDGET_STYLE, Plasma=$ACTIVE_PLASMA_THEME, Icons=$TARGET_ICON_THEME, Cursor=$TARGET_CURSOR_THEME"
fi

# [8/9] Dolphin Background Fix & KWin Reload
step 8 "$TOTAL_STEPS" "Dolphin solid background fix & KWin reload"
if [[ "$NO_FIX_DOLPHIN" -eq 1 ]]; then
    info "Skipped (--no-fix-dolphin)"
elif [[ ! -x "$SCRIPT_DIR/fix-dolphin-background.sh" ]]; then
    warn "Helper not found: $SCRIPT_DIR/fix-dolphin-background.sh"
elif [[ "$DRY_RUN" -eq 1 ]]; then
    run_quiet "$SCRIPT_DIR/fix-dolphin-background.sh" --dry-run || true
    info "[DRY-RUN] Would harden Dolphin background & reconfigure KWin"
else
    run_quiet "$SCRIPT_DIR/fix-dolphin-background.sh"
    reconfigure_kwin_if_reachable
    ok "Hardened Dolphin background & reloaded KWin configuration"
fi

# [9/9] Opt-in System Packages & Boot Themes (sudo)
step 9 "$TOTAL_STEPS" "Optional system packages & SDDM/Plymouth boot themes (opt-in)"
if [[ "$WITH_PACKAGES" -eq 0 && "$WITH_BOOT_THEMES" -eq 0 ]]; then
    info "Skipped (user-space only; pass --with-packages or --with-boot-themes to install via sudo)"
else
    if [[ "$WITH_PACKAGES" -eq 1 ]]; then
        local fed_ver="" arch=""
        fed_ver="$(detect_fedora_release)"
        arch="$(uname -m)"
        if [[ "$DRY_RUN" -eq 1 ]]; then
            info "[DRY-RUN] Would install missing Fedora${fed_ver:+ $fed_ver} RPMs (kvantum, qt6-qttools, unzip, sassc, dconf, ABI-matched darkly) via sudo dnf"
        elif command -v dnf >/dev/null 2>&1; then
            needed_pkgs=()
            for pkg in unzip zip dconf sassc kvantum qt6-qttools; do
                rpm -q "$pkg" >/dev/null 2>&1 || needed_pkgs+=("$pkg")
            done
            if [[ "${#needed_pkgs[@]}" -gt 0 ]]; then
                sudo dnf install -y "${needed_pkgs[@]}" >/dev/null
            fi
            if ! rpm -q darkly >/dev/null 2>&1; then
                local matched_darkly=""
                if [[ -n "$fed_ver" ]]; then
                    for cand in "$ASSETS_DIR"/darkly-*.fc"${fed_ver}"."${arch}".rpm; do
                        [[ -f "$cand" ]] && { matched_darkly="$cand"; break; }
                    done
                fi
                if [[ -n "$matched_darkly" ]]; then
                    sudo dnf install -y "$matched_darkly" >/dev/null || warn "Could not install $(basename "$matched_darkly"); keeping Kvantum/Breeze"
                elif [[ "$fed_ver" =~ ^[0-9]+$ && "$fed_ver" -ge 42 ]]; then
                    local copr_ok=0
                    if dnf copr --help >/dev/null 2>&1; then
                        sudo dnf copr enable -y deltacopy/darkly >/dev/null 2>&1 && copr_ok=1
                    elif command -v curl >/dev/null 2>&1; then
                        local repo_url="https://copr.fedorainfracloud.org/coprs/deltacopy/darkly/repo/fedora-${fed_ver}/deltacopy-darkly-fedora-${fed_ver}.repo"
                        curl -fsSL "$repo_url" | sudo tee "/etc/yum.repos.d/deltacopy-darkly-fedora-${fed_ver}.repo" >/dev/null && copr_ok=1
                    fi
                    if [[ "$copr_ok" -eq 1 ]]; then
                        sudo dnf install -y darkly >/dev/null || warn "Could not install darkly from COPR deltacopy/darkly for Fedora $fed_ver; keeping Kvantum/Breeze"
                    else
                        warn "Could not enable COPR deltacopy/darkly for Fedora $fed_ver; keeping Kvantum/Breeze"
                    fi
                fi
            fi
            ok "Verified Fedora${fed_ver:+ $fed_ver} theme packages"
        else
            warn "--with-packages currently supports Fedora dnf only"
        fi
    fi

    if [[ "$WITH_BOOT_THEMES" -eq 1 ]]; then
        if [[ "$DRY_RUN" -eq 1 ]]; then
            info "[DRY-RUN] Would install SDDM & Plymouth boot themes into /usr/share via sudo"
        else
            if [[ -f "$ASSETS_DIR/plasma6macos-sddm.zip" ]]; then
                sddm_stage="$(mktemp -d)"
                run_quiet unzip -oq "$ASSETS_DIR/plasma6macos-sddm.zip" -d "$sddm_stage"
                sudo mkdir -p /usr/share/sddm/themes /etc/sddm.conf.d
                [[ -d "$sddm_stage/tahoe-sddm" ]] && sudo cp -a "$sddm_stage/tahoe-sddm" /usr/share/sddm/themes/
                [[ -d "$sddm_stage/tahoe-sddm-dark" ]] && sudo cp -a "$sddm_stage/tahoe-sddm-dark" /usr/share/sddm/themes/
                if [[ -f "$sddm_stage/sddm.conf.d/kde_settings.conf" ]]; then
                    sudo cp -a "$sddm_stage/sddm.conf.d/kde_settings.conf" /etc/sddm.conf.d/kde_settings.conf
                fi
                rm -rf "$sddm_stage"
                ok "Installed Tahoe SDDM login theme"
            fi
            if [[ -f "$ASSETS_DIR/plasma6macos-plymouth-config.zip" ]] && command -v plymouth-set-default-theme >/dev/null 2>&1; then
                ply_stage="$(mktemp -d)"
                run_quiet unzip -oq "$ASSETS_DIR/plasma6macos-plymouth-config.zip" -d "$ply_stage"
                sudo mkdir -p /usr/share/plymouth/themes
                if [[ -d "$ply_stage/macOS" ]]; then
                    sudo rm -rf /usr/share/plymouth/themes/macOS
                    sudo cp -a "$ply_stage/macOS" /usr/share/plymouth/themes/macOS
                    sudo plymouth-set-default-theme -R macOS >/dev/null
                    ok "Installed macOS Plymouth boot theme"
                fi
                rm -rf "$ply_stage"
            fi
        fi
    fi
fi

echo
ok "macOS theme setup complete (mode=$MODE, style=$TARGET_WIDGET_STYLE, icons=$TARGET_ICON_THEME, cursor=$TARGET_CURSOR_THEME)."
