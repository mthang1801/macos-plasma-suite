#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DRY_RUN=0
SCREEN_FILTER="all"
DOCK_SCREEN="0"
ALL_SCREENS=0
TOPBAR_HEIGHT=34
TOPBAR_FONT_SIZE=0
TRANSPARENT_TOPBAR=1
FLOATING_TOPBAR=0
DOCK_HEIGHT=0
DOCK_BACKDROP="blur"
USE_EXTERNAL_APPGRID=0
BIND_META=1
KEEP_DOCK_WIDGETS=0
GLASS_LEVEL=35
GLASS_TINT="auto"
SKIP_THEME=0
THEME_MODE="dark"
THEME_MODE_SET=0
THEME_STYLE="auto"
CURSOR_THEME="auto"
WITH_PACKAGES=0
SKIP_PACKAGES=0
WITH_BOOT_THEMES=0
WITH_ISLAND_AI=0
SKIP_ISLAND_AI=0
VERBOSE=0
SKIP_INSTALL=0
SKIP_TOPBAR=0
SKIP_DOCK=0
SKIP_GLASS_SYNC=0
SKIP_CONTINUITY=0
SKIP_AGENT=0
FIX_DOLPHIN=0
DO_RESTART=0
NO_RESTART=0
DO_RESTORE=0
RESTORE_DIR=""
DO_UNINSTALL=0

SUITE_BACKUP_FILES=(
    "plasma-org.kde.plasma.desktop-appletsrc"
    "plasmashellrc"
    "kglobalshortcutsrc"
    "kwinrc"
    "kdeglobals"
    "plasmarc"
    "kcminputrc"
    "darklyrc"
    "Kvantum/kvantum.kvconfig"
    "gtk-3.0/settings.ini"
    "gtk-4.0/settings.ini"
    "xsettingsd/xsettingsd.conf"
)

ALL_PACKAGES=(
    "topbar (com.macosglass.topbar)"
    "controlcenter (com.macosglass.controlcenter)"
    "dock (com.macosglass.dock)"
    "island (com.macosglass.island)"
    "notifications (com.macosglass.notifications)"
    "visualintelligence (com.macosglass.visualintelligence)"
    "dock-pin-bridge (org.kde.plasma.expandingiconstaskmanager)"
)

REDUNDANT_DOCK_WIDGETS_JS='[
    "org.kde.plasma.kickoff",
    "org.kde.plasma.kicker",
    "org.kde.plasma.kickerdash",
    "org.kde.plasma.applicationdashboard",
    "org.kde.plasma.systemtray",
    "org.kde.plasma.digitalclock",
    "org.kde.plasma.clearclock",
    "com.github.prayag2.modernclock",
    "org.kde.plasma.marginsseparator",
    "org.kde.plasma.showdesktop",
    "org.kde.plasma.pager",
    "org.kde.plasma.panelspacer"
]'

usage() {
    cat <<EOF
Usage: $0 [options]
Install and configure the complete macOS Liquid Glass Plasma Suite in user-space:
1) macOS Theme & Style (Colors, Application Style, Plasma Style, Window Decorations, Icons, Pointers, Fonts, Tahoe Wallpaper)
2) All 6 Liquid Glass widgets (including Vietnamese Lunar Calendar) + dock-pin-bridge
3) Top Panel 3-zone layout, Floating Dock + Meta App Grid, Suite Liquid Glass sync, System Services agent, Phone Continuity daemon (iPhone ANCS + Android KDE Connect) and optional Island AI 6th tab.

Options:
  --full, --all                Enable complete 1-command setup (packages + theme + 6 widgets + Lunar Calendar + agent + continuity + Island AI + restart)
  --dry-run                    Preview every action without modifying files or Plasma
  --verbose                    Show verbose sub-script output instead of clean summary logs
  --skip-theme                 Skip macOS Theme & Style setup (install widgets & layouts only)
  --theme-mode <dark|light>    Theme appearance mode (default: dark, or light if --tint light)
  --theme-style <auto|darkly|kvantum|breeze>
                               Qt/KDE Application Style (default: auto -> Darkly -> Kvantum -> Breeze)
  --cursor <auto|mactahoe|whitesur>
                               Pointer theme for setup-macos-theme.sh (default: auto)
  --with-packages              Opt-in: install missing system/runtime packages (Fedora KDE 42-45 dnf, Arch pacman, Debian/Ubuntu apt) via sudo
  --skip-packages              Skip installing system packages even when --full is used
  --with-boot-themes           Opt-in: install SDDM & Plymouth boot themes into /usr/share via sudo
  --with-island-ai             Opt-in: download Go modules and enable the 6th Dynamic Island AI tab (needs go + agy)
  --skip-island-ai             Skip Island AI setup even when --full is used
  --screen <all|N>             Target screen for Top Panel (default: all)
  --dock-screen <N>            Target screen for Bottom Floating Dock (default: 0)
  --all-screens                Configure both Top Panel and Floating Dock on all screens
  --topbar-height <24-64>      Top Panel thickness in px (default: 34)
  --topbar-font-size <11-22>   Top Bar label font size in px (default: widget setting)
  --transparent-topbar         macOS Tahoe borderless transparent Top Bar (default)
  --topbar-bg                  Use translucent Liquid Glass bar background on Top Bar
  --floating-topbar            Keep Plasma floating mode enabled on Top Panel (default: docked)
  --dock-height <40-140>       Bottom Dock thickness in px (default: 68 blur / 92 popout)
  --dock-backdrop <blur|popout>
                               Dock backdrop style (default: blur)
  --external-appgrid           Use external dev.xarbit.appgrid instead of built-in App Grid
  --no-bind-meta               Skip binding Meta (Windows) + Alt+F1 to App Grid
  --keep-dock-widgets          Keep stock KDE widgets (Kickoff/Tray/Clock) on Bottom Panel
  --glass-level <0-100>        Liquid Glass profile across all 6 widgets (default: 35)
  --tint <auto|clear|dark|light|keep>
                               Liquid Glass tint mode across all 6 widgets (default: auto)
  --skip-install               Skip plasmoid package installation (layout & Glass sync only)
  --skip-topbar                Skip Top Panel creation/layout (Widgets A, D, F, B, E)
  --skip-dock                  Skip Bottom Floating Dock layout & Meta binding (Widget C)
  --skip-glass-sync            Skip suite-wide sync-glass.sh synchronization
  --skip-continuity            Skip installing/enabling macos-continuity.service (iPhone ANCS + Android KDE Connect)
  --with-continuity            Explicitly enable Phone Continuity bridge setup (enabled by default when deps are present)
  --skip-agent                 Skip building/installing macosglass-agent (optional System Services service; needs cargo)
  --fix-dolphin                Ensure Dolphin solid background (runs automatically with theme setup)
  --with-theme                 Explicitly enable theme setup (enabled by default; backwards-compatible flag)
  --restart                    Restart plasma-plasmashell once at the end
  --no-restart                 Do not restart plasma-plasmashell even when --full is used
  --restore [backup-dir]       Restore Plasma & theme configs from latest (or given) suite-* backup
  --uninstall                  Uninstall all 6 widgets + dock-pin-bridge, Phone Continuity and macosglass-agent
  -h, --help                   Show this help message

Shortcuts configured by default:
  Meta / Alt+F1                Open Liquid Glass App Grid Launcher Center
  Shift+Meta+Space             Launch Visual Intelligence (Screen OCR / QR / Ask AI)
  Top-Right Clock Pill         Slide open Notification & Widgets Center (with Vietnamese Lunar Calendar)

Examples:
  ./scripts/setup-all.sh
  $0 --full
  $0 --dry-run
  $0 --restart
  $0 --theme-mode light --glass-level 35 --tint light --restart
  $0 --skip-theme --topbar-height 34 --glass-level 40 --restart
  $0 --all-screens --restart
  $0 --restore --restart
  $0 --uninstall
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --full|--all)
            WITH_PACKAGES=1
            SKIP_THEME=0
            SKIP_CONTINUITY=0
            SKIP_AGENT=0
            WITH_ISLAND_AI=1
            DO_RESTART=1
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --verbose)
            VERBOSE=1
            shift
            ;;
        --skip-theme)
            SKIP_THEME=1
            shift
            ;;
        --with-theme)
            SKIP_THEME=0
            shift
            ;;
        --theme-mode)
            THEME_MODE="${2:?Missing value for --theme-mode}"
            THEME_MODE_SET=1
            shift 2
            ;;
        --theme-style)
            THEME_STYLE="${2:?Missing value for --theme-style}"
            shift 2
            ;;
        --cursor)
            CURSOR_THEME="${2:?Missing value for --cursor}"
            shift 2
            ;;
        --with-packages)
            WITH_PACKAGES=1
            SKIP_PACKAGES=0
            shift
            ;;
        --skip-packages)
            SKIP_PACKAGES=1
            WITH_PACKAGES=0
            shift
            ;;
        --with-boot-themes)
            WITH_BOOT_THEMES=1
            shift
            ;;
        --with-island-ai)
            WITH_ISLAND_AI=1
            SKIP_ISLAND_AI=0
            shift
            ;;
        --skip-island-ai)
            SKIP_ISLAND_AI=1
            WITH_ISLAND_AI=0
            shift
            ;;
        --screen)
            SCREEN_FILTER="${2:?Missing value for --screen}"
            shift 2
            ;;
        --dock-screen)
            DOCK_SCREEN="${2:?Missing value for --dock-screen}"
            shift 2
            ;;
        --all-screens)
            ALL_SCREENS=1
            SCREEN_FILTER="all"
            shift
            ;;
        --topbar-height)
            TOPBAR_HEIGHT="${2:?Missing value for --topbar-height}"
            shift 2
            ;;
        --topbar-font-size)
            TOPBAR_FONT_SIZE="${2:?Missing value for --topbar-font-size}"
            shift 2
            ;;
        --transparent-topbar)
            TRANSPARENT_TOPBAR=1
            shift
            ;;
        --topbar-bg)
            TRANSPARENT_TOPBAR=0
            shift
            ;;
        --floating-topbar)
            FLOATING_TOPBAR=1
            shift
            ;;
        --dock-height)
            DOCK_HEIGHT="${2:?Missing value for --dock-height}"
            shift 2
            ;;
        --dock-backdrop)
            DOCK_BACKDROP="${2:?Missing value for --dock-backdrop}"
            shift 2
            ;;
        --external-appgrid)
            USE_EXTERNAL_APPGRID=1
            shift
            ;;
        --no-bind-meta)
            BIND_META=0
            shift
            ;;
        --keep-dock-widgets)
            KEEP_DOCK_WIDGETS=1
            shift
            ;;
        --glass-level)
            GLASS_LEVEL="${2:?Missing value for --glass-level}"
            shift 2
            ;;
        --tint)
            GLASS_TINT="${2:?Missing value for --tint}"
            shift 2
            ;;
        --skip-install)
            SKIP_INSTALL=1
            shift
            ;;
        --skip-topbar)
            SKIP_TOPBAR=1
            shift
            ;;
        --skip-dock)
            SKIP_DOCK=1
            shift
            ;;
        --skip-glass-sync)
            SKIP_GLASS_SYNC=1
            shift
            ;;
        --skip-continuity)
            SKIP_CONTINUITY=1
            shift
            ;;
        --with-continuity)
            SKIP_CONTINUITY=0
            shift
            ;;
        --skip-agent)
            SKIP_AGENT=1
            shift
            ;;
        --fix-dolphin)
            FIX_DOLPHIN=1
            shift
            ;;
        --restart)
            DO_RESTART=1
            NO_RESTART=0
            shift
            ;;
        --no-restart)
            NO_RESTART=1
            DO_RESTART=0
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
        --uninstall)
            DO_UNINSTALL=1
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

if [[ "$SCREEN_FILTER" != "all" ]] && ! [[ "$SCREEN_FILTER" =~ ^[0-9]+$ ]]; then
    echo "Error: --screen must be 'all' or a non-negative integer (got '$SCREEN_FILTER')" >&2
    exit 1
fi

if ! [[ "$DOCK_SCREEN" =~ ^[0-9]+$ ]]; then
    echo "Error: --dock-screen must be a non-negative integer (got '$DOCK_SCREEN')" >&2
    exit 1
fi

if ! [[ "$TOPBAR_HEIGHT" =~ ^[0-9]+$ ]] || [[ "$TOPBAR_HEIGHT" -lt 24 || "$TOPBAR_HEIGHT" -gt 64 ]]; then
    echo "Error: --topbar-height must be between 24 and 64 (got '$TOPBAR_HEIGHT')" >&2
    exit 1
fi

if ! [[ "$TOPBAR_FONT_SIZE" =~ ^[0-9]+$ ]] || { [[ "$TOPBAR_FONT_SIZE" -ne 0 ]] && { [[ "$TOPBAR_FONT_SIZE" -lt 11 ]] || [[ "$TOPBAR_FONT_SIZE" -gt 22 ]]; }; }; then
    echo "Error: --topbar-font-size must be between 11 and 22 (got '$TOPBAR_FONT_SIZE')" >&2
    exit 1
fi

if ! [[ "$DOCK_HEIGHT" =~ ^[0-9]+$ ]] || { [[ "$DOCK_HEIGHT" -ne 0 ]] && { [[ "$DOCK_HEIGHT" -lt 40 ]] || [[ "$DOCK_HEIGHT" -gt 140 ]]; }; }; then
    echo "Error: --dock-height must be between 40 and 140 (got '$DOCK_HEIGHT')" >&2
    exit 1
fi

case "$DOCK_BACKDROP" in
    blur|popout) ;;
    *)
        echo "Error: --dock-backdrop must be 'blur' or 'popout' (got '$DOCK_BACKDROP')" >&2
        exit 1
        ;;
esac

if ! [[ "$GLASS_LEVEL" =~ ^[0-9]+$ ]] || [[ "$GLASS_LEVEL" -lt 0 || "$GLASS_LEVEL" -gt 100 ]]; then
    echo "Error: --glass-level must be between 0 and 100 (got '$GLASS_LEVEL')" >&2
    exit 1
fi

case "${GLASS_TINT,,}" in
    auto|clear|dark|light|keep) GLASS_TINT="${GLASS_TINT,,}" ;;
    *)
        echo "Error: --tint must be auto, clear, dark, light, or keep (got '$GLASS_TINT')" >&2
        exit 1
        ;;
esac

if [[ "$THEME_MODE_SET" -eq 0 && "$GLASS_TINT" == "light" ]]; then
    THEME_MODE="light"
fi

case "${THEME_MODE,,}" in
    dark|light) THEME_MODE="${THEME_MODE,,}" ;;
    *)
        echo "Error: --theme-mode must be 'dark' or 'light' (got '$THEME_MODE')" >&2
        exit 1
        ;;
esac

case "${THEME_STYLE,,}" in
    auto|darkly|kvantum|breeze) THEME_STYLE="${THEME_STYLE,,}" ;;
    *)
        echo "Error: --theme-style must be auto, darkly, kvantum, or breeze (got '$THEME_STYLE')" >&2
        exit 1
        ;;
esac

case "${CURSOR_THEME,,}" in
    auto|mactahoe|whitesur) CURSOR_THEME="${CURSOR_THEME,,}" ;;
    *)
        echo "Error: --cursor must be auto, mactahoe, or whitesur (got '$CURSOR_THEME')" >&2
        exit 1
        ;;
esac

if [[ "$SKIP_PACKAGES" -eq 1 ]]; then
    WITH_PACKAGES=0
fi
if [[ "$SKIP_ISLAND_AI" -eq 1 ]]; then
    WITH_ISLAND_AI=0
fi
if [[ "$NO_RESTART" -eq 1 ]]; then
    DO_RESTART=0
fi

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}"
BACKUP_BASE="$DATA_DIR/macos-plasma-suite/backups"
QDBUS_BIN="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"

restart_plasmashell_if_requested() {
    if [[ "$DO_RESTART" -eq 1 ]]; then
        echo "Restarting plasma-plasmashell..."
        systemctl --user restart plasma-plasmashell
    else
        echo "Note: Run the following command (or re-run with --restart) to reload plasmashell cleanly:"
        echo "  systemctl --user restart plasma-plasmashell"
    fi
}

if [[ "$DO_UNINSTALL" -eq 1 ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[DRY-RUN] Would uninstall all macOS Liquid Glass widgets + dock-pin-bridge via scripts/uninstall.sh all"
        echo "[DRY-RUN] Would remove the AI tab (Island AI) with them, if switched on, keeping its conversations"
        echo "[DRY-RUN] Would uninstall Phone Continuity user service via scripts/setup-continuity.sh --uninstall"
        echo "[DRY-RUN] Would uninstall macosglass-agent via scripts/setup-agent.sh --uninstall"
        exit 0
    fi
    "$SCRIPT_DIR/uninstall.sh" all
    if [[ -x "$SCRIPT_DIR/setup-continuity.sh" ]]; then
        "$SCRIPT_DIR/setup-continuity.sh" --uninstall || true
    fi
    if [[ -x "$SCRIPT_DIR/setup-agent.sh" ]]; then
        "$SCRIPT_DIR/setup-agent.sh" --uninstall || true
    fi
    echo "If you also want to restore your previous Plasma panel layout & shortcuts:"
    echo "  $0 --restore --restart"
    exit 0
fi

if [[ "$DO_RESTORE" -eq 1 ]]; then
    if [[ -z "$RESTORE_DIR" ]]; then
        if [[ ! -d "$BACKUP_BASE" ]]; then
            echo "Error: No backup directory found at $BACKUP_BASE" >&2
            exit 1
        fi
        RESTORE_DIR="$(find "$BACKUP_BASE" -mindepth 1 -maxdepth 1 -type d -name 'suite-*' | sort | tail -n 1)"
        if [[ -z "$RESTORE_DIR" ]]; then
            RESTORE_DIR="$(find "$BACKUP_BASE" -mindepth 1 -maxdepth 1 -type d | sort | tail -n 1)"
        fi
    fi

    if [[ -z "$RESTORE_DIR" || ! -d "$RESTORE_DIR" ]]; then
        echo "Error: Backup directory not found: ${RESTORE_DIR:-<none>}" >&2
        exit 1
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[DRY-RUN] Would restore Plasma configs into $CONFIG_DIR from $RESTORE_DIR"
        exit 0
    fi

    restored_any=0
    mkdir -p "$CONFIG_DIR"
    for rel in "${SUITE_BACKUP_FILES[@]}"; do
        if [[ -f "$RESTORE_DIR/$rel" ]]; then
            mkdir -p "$CONFIG_DIR/$(dirname "$rel")"
            cp -a "$RESTORE_DIR/$rel" "$CONFIG_DIR/$rel"
            echo "Restored $CONFIG_DIR/$rel"
            restored_any=1
        fi
    done

    if [[ -f "$RESTORE_DIR/.absent_configs" ]]; then
        while IFS= read -r rel; do
            [[ -n "$rel" ]] || continue
            if [[ -f "$CONFIG_DIR/$rel" ]]; then
                rm -f "$CONFIG_DIR/$rel"
                echo "Removed newly created $CONFIG_DIR/$rel (was absent before install)"
                restored_any=1
            fi
        done < "$RESTORE_DIR/.absent_configs"
    fi

    if [[ "$restored_any" -eq 0 ]]; then
        echo "Error: No Plasma/theme config backups found inside $RESTORE_DIR" >&2
        exit 1
    fi

    if [[ -n "$QDBUS_BIN" ]] && "$QDBUS_BIN" org.kde.KWin /KWin org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
        "$QDBUS_BIN" org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
    fi
    restart_plasmashell_if_requested
    exit 0
fi

preflight_checks() {
    local missing=()
    if [[ "$SKIP_THEME" -eq 0 ]]; then
        for cmd in unzip kwriteconfig6; do
            if ! command -v "$cmd" >/dev/null 2>&1; then
                missing+=("$cmd")
            fi
        done
    fi
    if [[ "$SKIP_INSTALL" -eq 0 ]]; then
        for cmd in kpackagetool6 jq python3; do
            if ! command -v "$cmd" >/dev/null 2>&1; then
                missing+=("$cmd")
            fi
        done
    fi
    if [[ "$SKIP_TOPBAR" -eq 0 || "$SKIP_DOCK" -eq 0 || "$SKIP_GLASS_SYNC" -eq 0 ]]; then
        if [[ -z "$QDBUS_BIN" ]]; then
            missing+=("qdbus (or qdbus-qt6)")
        fi
    fi
    if [[ "${#missing[@]}" -gt 0 ]]; then
        echo "Error: Missing required command(s): ${missing[*]}" >&2
        exit 1
    fi

    local warnings=()
    command -v spectacle >/dev/null 2>&1 || warnings+=("spectacle (Visual Intelligence screen capture)")
    command -v wl-copy >/dev/null 2>&1 || warnings+=("wl-copy (Clipboard actions)")
    command -v notify-send >/dev/null 2>&1 || warnings+=("notify-send (desktop alerts)")
    if command -v ldconfig >/dev/null 2>&1; then
        local ld_cache
        ld_cache="$(ldconfig -p 2>/dev/null || true)"
        grep -q 'libtesseract\.so\.5' <<< "$ld_cache" || warnings+=("libtesseract.so.5 (Visual Intelligence local OCR)")
    fi
    python3 -c 'import PIL' >/dev/null 2>&1 || warnings+=("python3-pillow (Visual Intelligence crop & QR decoder)")
    python3 -c 'import dbus_next, aiohttp' >/dev/null 2>&1 || warnings+=("python3-dbus-next + python3-aiohttp (Phone Continuity bridge for iPhone ANCS & Android KDE Connect)")

    if [[ "${#warnings[@]}" -gt 0 ]]; then
        echo "Optional runtime capabilities not detected:"
        for w in "${warnings[@]}"; do
            echo "  - $w"
        done
        echo
    fi
}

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

find_matching_darkly_rpm() {
    local fed_ver="$1" arch="$2"
    [[ -n "$fed_ver" ]] || return 1
    local candidate
    for candidate in "$REPO_ROOT/public"/darkly-*.fc"${fed_ver}"."${arch}".rpm; do
        if [[ -f "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

install_runtime_packages() {
    if [[ "$WITH_PACKAGES" -eq 0 ]]; then
        return 0
    fi

    local pkg_mgr=""
    if command -v dnf >/dev/null 2>&1; then
        pkg_mgr="dnf"
    elif command -v pacman >/dev/null 2>&1; then
        pkg_mgr="pacman"
    elif command -v apt-get >/dev/null 2>&1; then
        pkg_mgr="apt"
    else
        if [[ "$DRY_RUN" -eq 1 ]]; then
            echo "[DRY-RUN] No supported system package manager (dnf/pacman/apt-get) detected; would skip package install."
        else
            echo "Note: --with-packages supports dnf, pacman, and apt-get; install missing runtime dependencies manually." >&2
        fi
        return 0
    fi

    local needed=()
    local local_rpms=()
    local darkly_copr_ver=""
    local fed_ver="" arch=""
    arch="$(uname -m)"
    add_missing_pkg() {
        local pkg="$1" p
        for p in "${needed[@]}"; do
            [[ "$p" == "$pkg" ]] && return 0
        done
        needed+=("$pkg")
    }
    pkg_installed() {
        case "$pkg_mgr" in
            dnf) rpm -q "$1" >/dev/null 2>&1 ;;
            pacman) pacman -Qi "$1" >/dev/null 2>&1 ;;
            apt) dpkg -s "$1" >/dev/null 2>&1 ;;
        esac
    }

    case "$pkg_mgr" in
        dnf)
            fed_ver="$(detect_fedora_release)"
            for p in unzip zip jq spectacle wl-clipboard libnotify tesseract tesseract-langpack-eng tesseract-langpack-vie python3-pillow qt6-qttools; do
                pkg_installed "$p" || add_missing_pkg "$p"
            done
            command -v kwriteconfig6 >/dev/null 2>&1 || pkg_installed kf6-kconfig || add_missing_pkg kf6-kconfig
            command -v kpackagetool6 >/dev/null 2>&1 || pkg_installed kf6-kpackage || add_missing_pkg kf6-kpackage
            if [[ "$SKIP_THEME" -eq 0 ]]; then
                for p in dconf sassc kvantum; do
                    pkg_installed "$p" || add_missing_pkg "$p"
                done
                if ! pkg_installed darkly; then
                    local matched_rpm=""
                    if matched_rpm="$(find_matching_darkly_rpm "$fed_ver" "$arch")"; then
                        local_rpms+=("$matched_rpm")
                    elif [[ "$fed_ver" =~ ^[0-9]+$ && "$fed_ver" -ge 42 ]]; then
                        # Fedora 42-45+: use ABI-matched deltacopy/darkly COPR instead of cross-version fc42 RPM
                        darkly_copr_ver="$fed_ver"
                    fi
                fi
            fi
            if [[ "$SKIP_CONTINUITY" -eq 0 ]]; then
                python3 -c 'import dbus_next' >/dev/null 2>&1 || add_missing_pkg python3-dbus-next
                python3 -c 'import aiohttp' >/dev/null 2>&1 || add_missing_pkg python3-aiohttp
                command -v kdeconnect-cli >/dev/null 2>&1 || pkg_installed kde-connect || add_missing_pkg kde-connect
            fi
            if [[ "$SKIP_AGENT" -eq 0 ]] && ! command -v cargo >/dev/null 2>&1; then
                add_missing_pkg cargo
            fi
            if [[ "$WITH_ISLAND_AI" -eq 1 ]]; then
                for p in bubblewrap xdg-dbus-proxy pipewire-utils konsole; do
                    pkg_installed "$p" || add_missing_pkg "$p"
                done
                command -v go >/dev/null 2>&1 || add_missing_pkg golang
            fi
            ;;
        pacman)
            for p in unzip zip jq spectacle wl-clipboard libnotify tesseract tesseract-data-eng tesseract-data-vie python-pillow; do
                pkg_installed "$p" || add_missing_pkg "$p"
            done
            if [[ "$SKIP_THEME" -eq 0 ]]; then
                for p in dconf sassc kvantum; do
                    pkg_installed "$p" || add_missing_pkg "$p"
                done
            fi
            if [[ "$SKIP_CONTINUITY" -eq 0 ]]; then
                python3 -c 'import dbus_next' >/dev/null 2>&1 || add_missing_pkg python-dbus-next
                python3 -c 'import aiohttp' >/dev/null 2>&1 || add_missing_pkg python-aiohttp
                command -v kdeconnect-cli >/dev/null 2>&1 || pkg_installed kdeconnect || add_missing_pkg kdeconnect
            fi
            if [[ "$SKIP_AGENT" -eq 0 ]] && ! command -v cargo >/dev/null 2>&1; then
                add_missing_pkg rust
            fi
            if [[ "$WITH_ISLAND_AI" -eq 1 ]]; then
                for p in bubblewrap xdg-dbus-proxy pipewire konsole; do
                    pkg_installed "$p" || add_missing_pkg "$p"
                done
                command -v go >/dev/null 2>&1 || add_missing_pkg go
            fi
            ;;
        apt)
            for p in unzip zip jq kde-spectacle wl-clipboard libnotify-bin tesseract-ocr tesseract-ocr-eng tesseract-ocr-vie python3-pil; do
                pkg_installed "$p" || add_missing_pkg "$p"
            done
            if [[ "$SKIP_THEME" -eq 0 ]]; then
                for p in dconf-cli sassc qt6-style-kvantum; do
                    pkg_installed "$p" || add_missing_pkg "$p"
                done
            fi
            if [[ "$SKIP_CONTINUITY" -eq 0 ]]; then
                python3 -c 'import dbus_next' >/dev/null 2>&1 || add_missing_pkg python3-dbus-next
                python3 -c 'import aiohttp' >/dev/null 2>&1 || add_missing_pkg python3-aiohttp
                command -v kdeconnect-cli >/dev/null 2>&1 || pkg_installed kdeconnect || add_missing_pkg kdeconnect
            fi
            if [[ "$SKIP_AGENT" -eq 0 ]] && ! command -v cargo >/dev/null 2>&1; then
                add_missing_pkg cargo
            fi
            if [[ "$WITH_ISLAND_AI" -eq 1 ]]; then
                for p in bubblewrap xdg-dbus-proxy pipewire-bin konsole; do
                    pkg_installed "$p" || add_missing_pkg "$p"
                done
                command -v go >/dev/null 2>&1 || add_missing_pkg golang-go
            fi
            ;;
    esac

    local mgr_label="$pkg_mgr"
    if [[ "$pkg_mgr" == "dnf" && -n "$fed_ver" ]]; then
        mgr_label="dnf · Fedora $fed_ver $arch"
    fi
    echo "==> [0/8] System & Runtime Dependencies ($mgr_label)"
    if [[ "${#needed[@]}" -eq 0 && "${#local_rpms[@]}" -eq 0 && -z "$darkly_copr_ver" ]]; then
        echo "All required system and runtime packages are already installed."
        echo
        return 0
    fi

    local all_targets=("${needed[@]}" "${local_rpms[@]}")
    if [[ "$DRY_RUN" -eq 1 ]]; then
        if [[ "${#all_targets[@]}" -gt 0 ]]; then
            echo "[DRY-RUN] Would install missing $pkg_mgr package(s) via sudo: ${all_targets[*]}"
        fi
        if [[ -n "$darkly_copr_ver" ]]; then
            echo "[DRY-RUN] Would install ABI-matched darkly for Fedora $darkly_copr_ver ($arch) via COPR deltacopy/darkly (or fall back to Kvantum)"
        fi
        echo
        return 0
    fi

    if ! sudo -n true 2>/dev/null && [[ ! -t 0 ]]; then
        echo "Skipped automatic package install (sudo requires an interactive terminal)." >&2
        if [[ "${#all_targets[@]}" -gt 0 ]]; then
            echo "Install manually: sudo $pkg_mgr install -y ${all_targets[*]}" >&2
        fi
        if [[ -n "$darkly_copr_ver" ]]; then
            echo "Install Darkly for Fedora $darkly_copr_ver: sudo dnf copr enable -y deltacopy/darkly && sudo dnf install -y darkly" >&2
        fi
        echo
        return 0
    fi

    case "$pkg_mgr" in
        dnf)
            if [[ "${#all_targets[@]}" -gt 0 ]]; then
                sudo dnf install -y "${all_targets[@]}"
            fi
            if [[ -n "$darkly_copr_ver" ]]; then
                local copr_ok=0
                if dnf copr --help >/dev/null 2>&1; then
                    sudo dnf copr enable -y deltacopy/darkly && copr_ok=1
                elif command -v curl >/dev/null 2>&1; then
                    local repo_url="https://copr.fedorainfracloud.org/coprs/deltacopy/darkly/repo/fedora-${darkly_copr_ver}/deltacopy-darkly-fedora-${darkly_copr_ver}.repo"
                    curl -fsSL "$repo_url" | sudo tee "/etc/yum.repos.d/deltacopy-darkly-fedora-${darkly_copr_ver}.repo" >/dev/null && copr_ok=1
                fi
                if [[ "$copr_ok" -eq 1 ]]; then
                    sudo dnf install -y darkly || echo "Note: darkly package could not be installed for Fedora $darkly_copr_ver; theme setup will fall back to Kvantum." >&2
                else
                    echo "Note: could not enable COPR deltacopy/darkly for Fedora $darkly_copr_ver; theme setup will fall back to Kvantum." >&2
                fi
            fi
            ;;
        pacman)
            sudo pacman -S --needed --noconfirm "${all_targets[@]}"
            ;;
        apt)
            sudo apt-get update -qq
            sudo apt-get install -y "${all_targets[@]}"
            ;;
    esac
    # Refresh QDBUS_BIN in case qt6-qttools was just installed
    QDBUS_BIN="$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus || true)"
    echo
}

setup_island_ai_step() {
    echo "==> [7/8] Island AI (Dynamic Island 6th Tab)"
    if [[ "$WITH_ISLAND_AI" -eq 0 ]]; then
        echo "Skipped (optional; pass --with-island-ai or --full, or run './scripts/setup-island-ai.sh')."
        echo
        return 0
    fi
    if [[ ! -x "$SCRIPT_DIR/setup-island-ai.sh" ]]; then
        echo "Note: setup-island-ai.sh not found at $SCRIPT_DIR/setup-island-ai.sh" >&2
        echo
        return 0
    fi

    local agy_bin=""
    agy_bin="$(command -v agy 2>/dev/null || true)"
    if [[ -z "$agy_bin" && -x "$HOME/.local/bin/agy" ]]; then
        agy_bin="$HOME/.local/bin/agy"
    fi

    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "[DRY-RUN] Would download Go modules: go -C \"$REPO_ROOT/island-ai\" mod download"
        echo "[DRY-RUN] Would enable 6th Island AI tab via scripts/setup-island-ai.sh --yes --no-restart"
        if [[ -z "$agy_bin" ]]; then
            echo "[DRY-RUN] Note: Antigravity CLI ('agy') not detected yet; install via: curl -fsSL https://antigravity.google/cli/install.sh | bash && agy login"
        fi
        echo
        return 0
    fi

    if ! command -v go >/dev/null 2>&1; then
        echo "Skipped Island AI: Go toolchain ('go') not found. Install Go 1.27+ then run './scripts/setup-island-ai.sh'." >&2
        echo
        return 0
    fi
    if [[ -z "$agy_bin" ]]; then
        echo "Skipped Island AI: Antigravity CLI ('agy') not found." >&2
        echo "Install it first: curl -fsSL https://antigravity.google/cli/install.sh | bash && agy login" >&2
        echo "Then enable the AI tab: ./scripts/setup-island-ai.sh" >&2
        echo
        return 0
    fi
    if [[ -z "${XDG_RUNTIME_DIR:-}" ]] || ! systemctl --user show-environment >/dev/null 2>&1; then
        echo "Skipped Island AI (systemd --user bus unavailable in this shell; run './scripts/setup-island-ai.sh' in a graphical session)."
        echo
        return 0
    fi

    if [[ -f "$REPO_ROOT/island-ai/go.mod" ]]; then
        if [[ "$VERBOSE" -eq 1 ]]; then
            go -C "$REPO_ROOT/island-ai" mod download
        else
            go -C "$REPO_ROOT/island-ai" mod download >/dev/null
        fi
    fi

    "$SCRIPT_DIR/setup-island-ai.sh" --yes --no-restart \
        || echo "Warning: Island AI setup did not complete cleanly; run './scripts/setup-island-ai.sh --status' for details." >&2
    echo
}

install_runtime_packages
preflight_checks

SUITE_BACKUP_DIR=""
if [[ "$DRY_RUN" -eq 0 ]]; then
    SUITE_BACKUP_DIR="$BACKUP_BASE/suite-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$SUITE_BACKUP_DIR"
    : > "$SUITE_BACKUP_DIR/.absent_configs"
    for rel in "${SUITE_BACKUP_FILES[@]}"; do
        if [[ -f "$CONFIG_DIR/$rel" ]]; then
            mkdir -p "$SUITE_BACKUP_DIR/$(dirname "$rel")"
            cp -a "$CONFIG_DIR/$rel" "$SUITE_BACKUP_DIR/$rel"
        else
            printf '%s\n' "$rel" >> "$SUITE_BACKUP_DIR/.absent_configs"
        fi
    done
    echo "Suite backup created: $SUITE_BACKUP_DIR"
    echo "Rollback anytime: $0 --restore \"$SUITE_BACKUP_DIR\" --restart"
    echo
fi

echo "==> [1/8] macOS Theme & Style (Colors, Style, Icons, Pointers, Wallpaper)"
if [[ "$SKIP_THEME" -eq 1 ]]; then
    echo "Skipped (--skip-theme)."
elif [[ ! -x "$SCRIPT_DIR/setup-macos-theme.sh" ]]; then
    echo "Warning: setup-macos-theme.sh not found at $SCRIPT_DIR/setup-macos-theme.sh" >&2
else
    theme_args=(
        --mode "$THEME_MODE"
        --style "$THEME_STYLE"
        --cursor "$CURSOR_THEME"
        --no-backup
    )
    if [[ "$WITH_PACKAGES" -eq 1 ]]; then
        theme_args+=(--with-packages)
    fi
    if [[ "$WITH_BOOT_THEMES" -eq 1 ]]; then
        theme_args+=(--with-boot-themes)
    fi
    if [[ "$VERBOSE" -eq 1 ]]; then
        theme_args+=(--verbose)
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        theme_args+=(--dry-run)
    fi
    "$SCRIPT_DIR/setup-macos-theme.sh" "${theme_args[@]}"
fi
echo

echo "==> [2/8] Plasmoid Packages (6 Widgets + Vietnamese Lunar Calendar)"
if [[ "$SKIP_INSTALL" -eq 1 ]]; then
    echo "Skipped (--skip-install)."
elif [[ "$DRY_RUN" -eq 1 ]]; then
    echo "[DRY-RUN] Would sync shared/ and install into ${DATA_DIR}/plasma/plasmoids:"
    for pkg in "${ALL_PACKAGES[@]}"; do
        echo "  - $pkg"
    done
elif [[ "$VERBOSE" -eq 1 ]]; then
    "$SCRIPT_DIR/install.sh" all
else
    "$SCRIPT_DIR/install.sh" all | grep -E '^(Installed |Done!)' || true
fi
echo

echo "==> Resident System Services agent (optional)"
if [[ "$SKIP_AGENT" -eq 1 ]]; then
    echo "Skipped (--skip-agent)."
elif [[ ! -x "$SCRIPT_DIR/setup-agent.sh" ]]; then
    echo "Warning: setup-agent.sh not found at $SCRIPT_DIR/setup-agent.sh" >&2
else
    agent_args=(--install)
    if [[ "$DRY_RUN" -eq 1 ]]; then
        agent_args+=(--dry-run)
    fi
    "$SCRIPT_DIR/setup-agent.sh" "${agent_args[@]}" \
        || echo "Warning: macosglass-agent was not installed; System Services keeps using the Python probe." >&2
fi
echo

PLASMA_REACHABLE=0
if [[ -n "$QDBUS_BIN" ]] && "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.freedesktop.DBus.Peer.Ping >/dev/null 2>&1; then
    PLASMA_REACHABLE=1
fi

if [[ "$PLASMA_REACHABLE" -eq 0 && ( "$SKIP_TOPBAR" -eq 0 || "$SKIP_DOCK" -eq 0 || "$SKIP_GLASS_SYNC" -eq 0 ) ]]; then
    if [[ "$WITH_ISLAND_AI" -eq 1 ]]; then
        setup_island_ai_step
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        echo "Note: org.kde.plasmashell D-Bus service is not reachable in this shell."
        echo "Package install succeeded in preview mode; run inside an active Plasma 6 Wayland session to configure panels & Liquid Glass."
        exit 0
    fi
    echo "Note: org.kde.plasmashell D-Bus service is not reachable in this shell." >&2
    if [[ "$SKIP_INSTALL" -eq 0 ]]; then
        echo "Packages were installed into ${DATA_DIR}/plasma/plasmoids." >&2
        echo "Run the layout/Glass configuration inside an active KDE Plasma 6 session when ready." >&2
        exit 0
    fi
    exit 1
fi

ensure_top_panel_exists() {
    local js
    js="$(cat <<EOF
const SCREEN_FILTER = "$SCREEN_FILTER";
const ALL_SCREENS = $([[ "$ALL_SCREENS" -eq 1 ]] && echo "true" || echo "false");
const TARGET_HEIGHT = $TOPBAR_HEIGHT;
const FLOATING = $([[ "$FLOATING_TOPBAR" -eq 1 ]] && echo "true" || echo "false");
const DRY_RUN = $([[ "$DRY_RUN" -eq 1 ]] && echo "true" || echo "false");

const allPanels = panels();
const existingScreens = {};
for (let i = 0; i < allPanels.length; ++i) {
    const p = allPanels[i];
    if (String(p.location) === "top" || p.location === 3) {
        existingScreens[String(p.screen)] = true;
    }
}

const neededScreens = [];
if (SCREEN_FILTER !== "all") {
    if (!existingScreens[String(SCREEN_FILTER)]) {
        neededScreens.push(Number(SCREEN_FILTER));
    }
} else if (ALL_SCREENS) {
    const seenDesktops = {};
    const dList = desktops();
    for (let i = 0; i < dList.length; ++i) {
        const sc = Number(dList[i].screen);
        if (sc >= 0 && !seenDesktops[String(sc)]) {
            seenDesktops[String(sc)] = true;
            if (!existingScreens[String(sc)]) {
                neededScreens.push(sc);
            }
        }
    }
    if (neededScreens.length === 0 && Object.keys(existingScreens).length === 0) {
        neededScreens.push(0);
    }
} else if (Object.keys(existingScreens).length === 0) {
    neededScreens.push(0);
}

const out = [];
for (let i = 0; i < neededScreens.length; ++i) {
    const sc = neededScreens[i];
    if (DRY_RUN) {
        out.push("CREATED_DRY|screen=" + sc + "|height=" + TARGET_HEIGHT);
    } else {
        const p = new Panel("org.kde.panel");
        p.screen = sc;
        p.location = "top";
        p.height = TARGET_HEIGHT;
        try { p.floating = FLOATING; } catch (e) {}
        try { p.hiding = "none"; } catch (e) {}
        try { p.lengthMode = "fill"; } catch (e) {}
        try { p.opacity = "translucent"; } catch (e) {}
        try { p.addWidget("org.kde.plasma.systemtray"); } catch (e) {}
        out.push("CREATED_APPLY|panel=" + p.id + "|screen=" + sc);
    }
}
print(out.join("\n"));
EOF
)"
    local out
    out="$("$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$js")"
    if [[ -n "$out" ]]; then
        while IFS= read -r line; do
            case "$line" in
                CREATED_DRY\|*)
                    echo "[DRY-RUN] No top panel present; apply mode would create Top Panel (${line#CREATED_DRY|}) with TopBar + Island + Visual Intelligence + System Tray + Control Center + Notification Clock."
                    ;;
                CREATED_APPLY\|*)
                    echo "Created base Top Panel (${line#CREATED_APPLY|})"
                    ;;
            esac
        done <<< "$out"
        if [[ "$DRY_RUN" -eq 0 ]]; then
            sleep 0.4
        fi
    fi
}

echo "==> [3/8] Top Panel Layout (Widgets A, D, F, B, E)"
if [[ "$SKIP_TOPBAR" -eq 1 ]]; then
    echo "Skipped (--skip-topbar)."
else
    ensure_top_panel_exists
    topbar_args=(
        --mode 3zone
        --middle island
        --screen "$SCREEN_FILTER"
        --height "$TOPBAR_HEIGHT"
        --ensure-topbar
        --ensure-island
        --ensure-visualintelligence
        --ensure-controlcenter
        --replace-controlhub
        --ensure-notifications
        --replace-clock
        --clean-macos
    )
    if [[ "$TOPBAR_FONT_SIZE" -gt 0 ]]; then
        topbar_args+=(--font-size "$TOPBAR_FONT_SIZE")
    fi
    if [[ "$TRANSPARENT_TOPBAR" -eq 1 ]]; then
        topbar_args+=(--transparent)
    else
        topbar_args+=(--show-bg)
    fi
    if [[ "$FLOATING_TOPBAR" -eq 0 ]]; then
        topbar_args+=(--docked)
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        topbar_args+=(--dry-run)
    fi
    "$SCRIPT_DIR/apply-topbar-layout.sh" "${topbar_args[@]}"
fi
echo

cleanup_redundant_bottom_widgets() {
    if [[ "$KEEP_DOCK_WIDGETS" -eq 1 || "$SKIP_TOPBAR" -eq 1 ]]; then
        return 0
    fi
    local screen_filter_dock="$DOCK_SCREEN"
    if [[ "$ALL_SCREENS" -eq 1 ]]; then
        screen_filter_dock="all"
    fi
    local js
    js="$(cat <<EOF
const SCREEN_FILTER = "$screen_filter_dock";
const DRY_RUN = $([[ "$DRY_RUN" -eq 1 ]] && echo "true" || echo "false");
const SKIP_TOPBAR = $SKIP_TOPBAR;
const REDUNDANT = $REDUNDANT_DOCK_WIDGETS_JS;

const allPanels = panels();
let hasTopPanel = false;
for (let i = 0; i < allPanels.length; ++i) {
    if (String(allPanels[i].location) === "top" || allPanels[i].location === 3) {
        hasTopPanel = true;
        break;
    }
}
if (!hasTopPanel && (!DRY_RUN || SKIP_TOPBAR === 1)) {
    print("");
} else {
    const out = [];
    for (let i = 0; i < allPanels.length; ++i) {
        const p = allPanels[i];
        const isBottom = (String(p.location) === "bottom" || p.location === 4);
        const matchesScreen = (SCREEN_FILTER === "all" || String(p.screen) === SCREEN_FILTER);
        if (!isBottom || !matchesScreen) {
            continue;
        }
        const ws = p.widgets();
        const removed = [];
        const appgrid = [];
        const dock = [];
        const other = [];
        const bridge = [];
        for (let j = 0; j < ws.length; ++j) {
            const w = ws[j];
            const t = String(w.type);
            if (REDUNDANT.indexOf(t) !== -1) {
                removed.push(t + "#" + w.id);
                if (!DRY_RUN) {
                    w.remove();
                }
            } else if (t === "dev.xarbit.appgrid") {
                appgrid.push(w);
            } else if (t === "com.macosglass.dock") {
                dock.push(w);
            } else if (t === "org.kde.plasma.expandingiconstaskmanager") {
                bridge.push(w);
            } else {
                other.push(w);
            }
        }
        if (removed.length > 0) {
            if (DRY_RUN) {
                out.push("DRY_CLEAN|panel=" + p.id + "|" + removed.join(", "));
            } else {
                const ord = appgrid.concat(dock, other, bridge).map(function(x) { return x.id; }).join(";");
                out.push("CLEANED|panel=" + p.id + "|" + removed.join(", ") + "|" + ord);
            }
        }
    }
    print(out.join("\n"));
}
EOF
)"
    local res
    res="$("$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$js")"
    if [[ -n "$res" ]]; then
        local pairs=()
        while IFS= read -r line; do
            case "$line" in
                DRY_CLEAN\|*)
                    local rest="${line#DRY_CLEAN|}"
                    echo "[DRY-RUN] Would remove duplicate stock taskbar widgets on bottom ${rest%%|*}: ${rest#*|}"
                    ;;
                CLEANED\|*)
                    local rest="${line#CLEANED|}"
                    local pid="${rest%%|*}"
                    pid="${pid#panel=}"
                    local tail="${rest#*|}"
                    local rlist="${tail%%|*}"
                    local ord="${tail#*|}"
                    echo "Removed redundant bottom panel widgets on Panel $pid: $rlist"
                    pairs+=("${pid}|${ord}")
                    ;;
            esac
        done <<< "$res"
        if [[ "$DRY_RUN" -eq 0 && "${#pairs[@]}" -gt 0 ]]; then
            sleep 0.4
            local p2="const ORDERS = {"
            for pair in "${pairs[@]}"; do
                p2+=$'\n'"  \"${pair%%|*}\": \"${pair#*|*}\","
            done
            p2+=$'\n'"};"$'\n'"$(cat <<'EOF'
const ps = panels();
for (let i = 0; i < ps.length; ++i) {
    const k = String(ps[i].id);
    if (ORDERS[k] !== undefined) {
        ps[i].currentConfigGroup = ["General"];
        ps[i].writeConfig("AppletOrder", ORDERS[k]);
        try { ps[i].reloadConfig(); } catch (e) {}
    }
}
EOF
)"
            "$QDBUS_BIN" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$p2" >/dev/null
        fi
    fi
}

echo "==> [4/8] Bottom Floating Dock & Meta Launcher (Widget C)"
if [[ "$SKIP_DOCK" -eq 1 ]]; then
    echo "Skipped (--skip-dock)."
else
    dock_args=(--backdrop "$DOCK_BACKDROP")
    if [[ "$ALL_SCREENS" -eq 1 ]]; then
        dock_args+=(--all-screens)
    else
        dock_args+=(--screen "$DOCK_SCREEN")
    fi
    if [[ "$DOCK_HEIGHT" -gt 0 ]]; then
        dock_args+=(--height "$DOCK_HEIGHT")
    fi
    if [[ "$USE_EXTERNAL_APPGRID" -eq 1 ]]; then
        dock_args+=(--keep-appgrid)
    else
        dock_args+=(--builtin-appgrid)
    fi
    if [[ "$BIND_META" -eq 1 ]]; then
        dock_args+=(--bind-meta)
    else
        dock_args+=(--no-bind-meta)
    fi
    if [[ "$DRY_RUN" -eq 1 ]]; then
        dock_args+=(--dry-run)
    fi
    "$SCRIPT_DIR/apply-dock-layout.sh" "${dock_args[@]}"
    cleanup_redundant_bottom_widgets
fi
echo

echo "==> [5/8] Suite Liquid Glass Synchronization"
if [[ "$SKIP_GLASS_SYNC" -eq 1 ]]; then
    echo "Skipped (--skip-glass-sync)."
else
    if [[ "$DRY_RUN" -eq 0 ]]; then
        sleep 0.4
        "$SCRIPT_DIR/sync-glass.sh" --level "$GLASS_LEVEL" --tint "$GLASS_TINT"
    else
        echo -n "[DRY-RUN] Glass profile preview: "
        "$SCRIPT_DIR/sync-glass.sh" --level "$GLASS_LEVEL" --tint "$GLASS_TINT" --dry-run
    fi
fi
echo

echo "==> [6/8] Phone Continuity Bridge (iPhone BLE ANCS + Android KDE Connect)"
if [[ "$SKIP_CONTINUITY" -eq 1 ]]; then
    echo "Skipped (--skip-continuity)."
elif [[ ! -x "$SCRIPT_DIR/setup-continuity.sh" ]]; then
    echo "Warning: setup-continuity.sh not found at $SCRIPT_DIR/setup-continuity.sh" >&2
elif [[ "$DRY_RUN" -eq 1 ]]; then
    if python3 -c 'import dbus_next, aiohttp' >/dev/null 2>&1; then
        "$SCRIPT_DIR/setup-continuity.sh" --install --dry-run
    elif [[ "$WITH_PACKAGES" -eq 1 ]]; then
        echo "[DRY-RUN] Would install continuity/ and enable macos-continuity.service (after installing python3-dbus-next / python3-aiohttp)"
        if [[ -x "$SCRIPT_DIR/setup-iphone-le.sh" ]]; then
            "$SCRIPT_DIR/setup-iphone-le.sh" --install --dry-run
        fi
    else
        echo "Skipped (optional python3 modules 'dbus_next' and 'aiohttp' not installed; run './scripts/setup-continuity.sh --install' once available)."
    fi
elif ! python3 -c 'import dbus_next, aiohttp' >/dev/null 2>&1; then
    echo "Skipped (optional python3 modules 'dbus_next' and 'aiohttp' not installed; run './scripts/setup-continuity.sh --install' once available)."
elif [[ -z "${XDG_RUNTIME_DIR:-}" ]] || ! systemctl --user show-environment >/dev/null 2>&1; then
    echo "Skipped (systemd --user bus unavailable in this shell; run './scripts/setup-continuity.sh --install' in a graphical session)."
else
    "$SCRIPT_DIR/setup-continuity.sh" --install --no-qr
fi
echo

setup_island_ai_step

echo "==> [8/8] Additional Fixes"
if [[ "$FIX_DOLPHIN" -eq 1 && "$SKIP_THEME" -eq 1 ]]; then
    if [[ "$DRY_RUN" -eq 1 ]]; then
        "$SCRIPT_DIR/fix-dolphin-background.sh" --dry-run
    else
        "$SCRIPT_DIR/fix-dolphin-background.sh"
    fi
elif [[ "$SKIP_THEME" -eq 0 ]]; then
    echo "Dolphin solid background fix already applied during theme step."
else
    echo "None requested."
fi
echo

echo "============================================================"
if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Dry-run completed (no files or Plasma panels were modified)."
else
    echo "macOS Liquid Glass Plasma Suite configured successfully!"
    echo "  Backup  : $SUITE_BACKUP_DIR"
    echo "  Rollback: $0 --restore \"$SUITE_BACKUP_DIR\" --restart"
    echo "  Shortcuts & Features:"
    echo "    - Meta / Alt+F1        : App Grid Launcher Center"
    echo "    - Shift+Meta+Space     : Visual Intelligence (OCR / QR / Ask AI)"
    echo "    - Top-Right Clock Pill : Notification & Widgets Center (with Vietnamese Lunar Calendar)"
    echo "    - Phone Continuity     : ./scripts/setup-continuity.sh --qr (or 'QR Pair' / 'Pair' inside Dynamic Island -> Live)"
    if [[ "$SKIP_AGENT" -eq 0 ]]; then
        echo "    - System Services agent: ./scripts/setup-agent.sh --status"
    fi
    if [[ "$WITH_ISLAND_AI" -eq 1 ]]; then
        echo "    - Island AI (6th tab)  : ./scripts/setup-island-ai.sh --status"
    fi
    echo
    restart_plasmashell_if_requested
fi

