# Changelog

All notable changes to **macOS Liquid Glass Plasma Suite** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.2.0] - 2026-12-15

### Added
- **Integrated macOS Theme & Style Setup:** Packaged `public/plasma6macos-plasma-theme.zip` and integrated user-space theme provisioning (`scripts/setup-macos-theme.sh`) as Step `[1/6]` in `scripts/install-suite.sh` with unified config backup and `.absent_configs` lossless rollback.
- **Dock-Safe Live Dark ↔ Light Switcher:** Added `plasmoids/controlcenter/contents/code/theme_switcher.py` and `scripts/switch-theme.sh`, placing the live **Dark / Light** (`appearance`) circle button directly in Control Center Row 1 beside Bluetooth (while keeping Mission Control available under Edit Controls).
- **Dynamic Island & Control Center Now Playing Click-to-Focus & Page Redirect:** Added `plasmoids/island/contents/code/mpris_url_probe.py`, `TaskManager.TasksModel` window matching, reverse-DNS identity cleanup (e.g., `Mozilla Firefox`), clickable player pill / album art / metadata area, `xesam:url` web page link pill, and clean Wayland focus handoff + Island collapse.
- **Bilingual Documentation & GitHub Metadata:** Promoted English as primary `README.md` with full `README.vi.md` companion, added Dark & Light preview galleries, refreshed all Animated WebP demos (`docs/media/`), standardized `v1.2.0` bilingual plasmoid `metadata.json` (`Name[vi]`, `Description[vi]`, `BugReportUrl`), `CONTRIBUTING.md`, and `.github/` issue/PR templates.

## [1.1.0] - 2026-12-15

### Added
- **Unified Installer (`scripts/install-suite.sh`):** Added one-command installation supporting `--dry-run`, `--restore`, `--uninstall`, `--all-screens`, `--glass-level`, and `--tint`.
- **Full Suite Visual Demos:** Recorded initial end-to-end Animated WebP demos in `docs/media/` and documented them in `README.md`.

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

[1.2.0]: https://github.com/mthang1801/macos-plasma-suite/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/mthang1801/macos-plasma-suite/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/mthang1801/macos-plasma-suite/releases/tag/v1.0.0
