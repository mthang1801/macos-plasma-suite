#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
    cat <<EOF
Usage: $0 [options]
One-command full installation for macOS Liquid Glass Plasma Suite on KDE Plasma 6 (Wayland · Fedora KDE 42–45, Arch, Debian/Ubuntu).

Installs and configures every project feature in a single run:
  1) Missing system & runtime packages (Theme, OCR Vietnamese/English, Phone Continuity, Island AI)
  2) macOS Sequoia/Tahoe Theme & Style (Colors, Darkly/Kvantum, Icons, Cursors, SF Pro Fonts, Wallpaper, Dolphin fix)
  3) All 6 Liquid Glass widgets + Dock pin bridge (with Vietnamese Lunar Calendar enabled by default)
  4) Resident Rust System Services & Notification History agent (macosglass-agent)
  5) Top Panel 3-zone layout, Bottom Floating Dock + Meta App Grid, Liquid Glass sync & global shortcuts
  6) Phone Continuity bridge (iPhone BLE ANCS + Android KDE Connect + 2-way Clipboard)
  7) Island AI 6th Dynamic Island tab (when Go and Antigravity CLI 'agy' are available)
  8) Automatic config backup (rollback anytime via --restore) and a single Plasma restart at the end

Common options (forwarded to scripts/install-suite.sh --full --restart):
  --dry-run                Preview every step without modifying files, packages, or Plasma
  --theme-mode <dark|light>
                           Initial appearance mode (default: dark)
  --all-screens            Configure Top Panel and Floating Dock on every connected display
  --with-boot-themes       Also install SDDM login and Plymouth boot themes (sudo)
  --skip-packages          Skip installing system packages via dnf/pacman/apt-get
  --skip-island-ai         Install the 5-tab Island without Island AI
  --skip-continuity        Skip Phone Continuity daemon setup
  --skip-agent             Skip building/installing macosglass-agent
  --no-restart             Do not restart plasma-plasmashell automatically at the end
  --restore [backup-dir]   Restore previous Plasma & theme backup
  --uninstall              Uninstall all suite widgets, Continuity, agent, and Island AI
  --verbose                Show full sub-script output
  -h, --help               Show this help message

Quick 1-command install from scratch:
  git clone https://github.com/mthang1801/macos-plasma-suite && ./macos-plasma-suite/scripts/setup-all.sh
EOF
}

for arg in "$@"; do
    case "$arg" in
        -h|--help)
            usage
            exit 0
            ;;
    esac
done

exec "$SCRIPT_DIR/install-suite.sh" --full --restart "$@"
