# Changelog

All notable changes to **macOS Liquid Glass Plasma Suite** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - 2026-12-15

### Added
- **[A] Top Menu Bar (`com.macosglass.topbar`):** Apple/System Logo menu, active app indicator scoped per monitor, native DBusMenu integration with `org.kde.kappmenuview` HTTP bridge, cascading submenus, Help menu search, borderless Tahoe transparent bar mode, and live height/font controls.
- **[B] Control Center (`com.macosglass.controlcenter`):** macOS Tahoe floating bubble layout & frosted blur sheet modes, `System Services` live camera/mic/screen-capture detector, multi-display brightness & audio sliders, Focus DND, KWin Overview (Mission Control), and suite-wide macOS 27 Liquid Glass intensity/opacity sync slider (`suite_glass_sync.py`).
- **[C] Floating Dock (`com.macosglass.dock` & `dock-pin-bridge`):** GPU parabolic cursor magnification, spring hover bounce, PipeWire live mini-window previews, drag-to-reorder launchers synced with Plasma's task model, Pin to Task Manager bridge, and native Liquid Glass App Grid Launcher Center bound to `Meta` on the active screen.
- **[D] Dynamic Island (`com.macosglass.island`):** iPhone/macOS 27 `LayerShell.Window` Monolithic Morph expansion, Now Playing artwork/visualizer + inline volume bar, Live Activities v2 (file transfer progress, Bluetooth battery & AC/Battery banners), Privacy Live Badge, Pomodoro Timer, and File Drop Shelf.
- **[E] Notification & Widgets Center (`com.macosglass.notifications`):** Top Bar Clock/Date pill with unread badge + Focus status, right-edge `LayerShell.Window` slide-in Liquid Glass drawer powered by `NotificationManager.Notifications`, Interactive Monthly Calendar, Weather Summary, Batteries & KDE Connect devices, and World Clocks.
- **[F] Visual Intelligence (`com.macosglass.visualintelligence`):** `Shift+Meta+Space` (`Meta+Shift+Space`) freeze-frame Liquid Glass screen overlay, instant local OCR via `libtesseract.so.5.5`, zero-dependency pure-Python ISO/IEC 18004 QR decoder (URL / Wi-Fi / Email / Phone / OTP), smart clickable entity chips, and optional privacy-first Ask AI.
- **Monorepo Tooling:** `install.sh`, `uninstall.sh`, `sync-shared.sh`, `apply-topbar-layout.sh` (`--ensure-topbar`, `--ensure-controlcenter`, `--ensure-island`, `--ensure-notifications`, `--replace-clock`, `--ensure-visualintelligence`), `apply-dock-layout.sh`, `sync-glass.sh`, `visual-intelligence.sh`, `setup-macos-theme.sh`, `fix-dolphin-background.sh`, `preview.sh`, and `sandbox-desktop.sh`.
- **Repository Standards:** Added MIT `LICENSE`, `.gitattributes`, `.editorconfig`, `.gitignore` expansion, and updated `README.md`.
