# Changelog

All notable changes to **macOS Liquid Glass Plasma Suite** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Security
- **Visual Intelligence no longer exposes secrets on the command line:** the AI key, prompts, screen text and copied text (including Wi-Fi passwords from QR codes) were visible to every user of the computer and stayed in `plasmashell` memory until logout. They now travel in a one-shot file inside the private runtime directory, and `gemini`, `claude` and Klipper no longer receive them as arguments either. `vi_engine.py ask` and `copy-text` take `--request-file` instead of the old options.

### Added
- **Notification history:** with `macosglass-agent` running, the Notification Center keeps notifications through logouts and restarts (7 days by default, 0 to 30, at most 5,000; 0 switches it off and deletes them) and loads them page by page, with Undo after "Clear All" and an "↑ N new" button. The texts are stored unencrypted in `~/.local/share/macos-plasma-suite/history/`; `setup-agent.sh --uninstall` names that folder and leaves it. Without the agent the Center works as before.
- **Link buttons:** a message with a web address gets an "Open link · host" button (at most three), and the details of an iPhone message from a known app get a button for its web version. A text that the iPhone cut now ends in "…", and an address cut off there gets no button; this needs the updated `macos-continuity` service.
- **System Services agent (optional, `macosglass-agent`):** a user service that tells the Control Center about camera, microphone, screen capture, sleep blocker, location and Night Light changes instead of the Control Center polling with its Python probe, which stays as the fallback. Building it needs Rust and `cargo`; nothing it reads leaves the machine. `scripts/setup-agent.sh --install|--status|--uninstall` manages it (`--uninstall` stops it and removes its two files), and `install-suite.sh --skip-agent` does not install or update it.
- **Sound, trash and app list through the agent:** with `macosglass-agent` running, the Control Center shows volume, mute and output device as they change, and the Dock shows a change in the trash within a second instead of up to 15 s and no longer starts a Python helper every 15 s. Opening the app grid, apps and folders runs the agent's program instead of Python. Without the agent the widgets work as before.
- **Menus, widgets and theme through the agent:** with `macosglass-agent` running, the Top Bar needs no resident Python process for each screen any more, and weather, KDE Connect devices, world clocks, the light and dark switch and the glass sync run in Rust. Without the agent, or with an older one, the widgets use their Python helpers as before.
- **Visual Intelligence through the agent:** with `macosglass-agent` running, taking the picture, reading text and QR codes, copying and Ask AI run in Rust and no Python is started; reading a whole dark screen takes about 40 % less time. It also reads larger, slanted and scaled QR codes. Without the agent, or with an older one, the widget uses its Python helper as before.
- **Island AI preview (`island-ai/`, optional):** a sixth Dynamic Island tab for chatting with Gemini, resizable up to 600 × 800 logical pixels. The suite installer alone does not add it, and the other five tabs keep their size.
- **Island AI composer:** attach images, text files and PDFs, find files with `@` in folders you added, choose the Gemini model and effort, and record voice clips. Stop now ends only the current answer, the draft survives a tab change, and the Island stays usable while a KDE file dialog is open.
- **Island AI can be switched on (one computer so far):** `scripts/setup-island-ai.sh` adds the tab and its helper with one command, and `--remove` takes them away. Answers go on with the tab closed and end with a notification; the tab uses the sign-in `agy` already keeps in KWallet; deleting a conversation also removes `agy`'s own copy (tried with made-up files only). Tested in a VM with a stand-in for `agy`, not yet with the real one on a real desktop; see [Island AI](docs/island-ai/README.md).
- **Unified Phone Continuity Bridge (`continuity/` + Dynamic Island):**
  - **iPhone Continuity (0 third-party iOS apps):** Pure user-space Python `asyncio` daemon (`macos-continuity.service`) with BlueZ BLE **ANCS** (`SolicitUUIDs` advertising, multi-packet UTF-8 attribute assembly, contextual 1-click **OTP** extraction, incoming call `Accept`/`Decline`, battery reporting) + dual-site `aiohttp` 2-way Clipboard API (`127.0.0.1:18765` QML long-poll & RFC1918/Tailscale LAN `0.0.0.0:8765`), pure-Python ISO QR pairing page (`/setup`) with browser text send/receive box, iOS HTTP-safe copy fallback, and 1-tap Apple Shortcuts `?token=` URLs for Back Tap.
  - **Android / KDE Connect Bridge (`continuity/kdeconnect_bridge.py`):** Session D-Bus integration (`org.kde.kdeconnect`) unifying Android devices inside Dynamic Island's **Phone Continuity** card alongside iPhone: live battery/charging badge, automatic 2-way clipboard push, Android notifications with 1-click **OTP** extraction, inline **Quick Reply** & remote **Dismiss**, incoming call **Mute**, **Find Phone (Ring)**, and 1-click KDE Connect pairing launcher.
- **Benchmarks & install size** in both READMEs, measured in an isolated session with `tests/bench/measure.sh`.
- **Suite Integration:** Integrated `scripts/setup-continuity.sh` cleanly into `scripts/install-suite.sh` (`--skip-continuity` / `--with-continuity` / `--uninstall`) and refreshed `README.md` and `README.vi.md`.

### Fixed
- **Top Bar menus:** an application that offers its menu a moment after its window opened kept the substitute "File, Window, Help" menus until you changed windows. A click on an entry of the previous application, made while the next menu was loading, could reach the wrong application, and one whose connection broke could be sent twice. Changing windows asked for the menu up to four times; now once.
- **Weather:** when the place or unit changed twice in a row, the older answer could be shown last.
- **Theme switch keeps your wallpaper:** switching between light and dark replaced the wallpaper of every screen with the Tahoe one. Now only a screen that shows the Tahoe wallpaper changes to its light or dark version; a picture of your own stays.
- **Theme switch with the agent:** where `~/.config/gtk-4.0` is a link to the folder of a theme, switching replaced the files of that theme with links to themselves, and GTK 4 programs lost their style. The folder now becomes your own first and the theme stays as it is.
- **A burst of notifications costs the desktop less:** 2,000 in 60 s paused the open Notification Center for up to 32 ms instead of 217 ms (closed: 16 instead of 139 ms, "Clear All": 72 instead of 159 ms; with the history on, in an isolated session). The unread count on the clock was also counted anew at every message; now at most every 200 ms.
- **iPhone notifications come back by themselves** after a pairing that failed, a phone that went out of reach or Bluetooth switched off and on: `macos-continuity` could stay stuck or invisible to the phone until it was restarted. It now gives up on a request Bluetooth never answers and tries again, and announces itself anew when Bluetooth returns, unless you switched advertising off. While Bluetooth is off it says so instead of filling the log with errors.
- **Desktop hang when many notifications arrive at once** (for example the first sync of a phone): for every message the Notification Center rebuilt all its cards on every screen, even while closed. 200 messages in 10 s froze `plasmashell` for 4-7 s at a time and took about 2 GB. It now changes only the cards that differ, builds only the visible ones and leaves the cards alone while closed: longest pause 11-67 ms, about 10 MB. An open "Details" card and the scroll position also survive new messages.
- **Notification Center:** the red bar marked normal messages instead of critical ones, and "Clear All" stopped after 200 rows.
- **Desktop freezes that grow with uptime:** Topbar, Control Center, Dynamic Island and Visual Intelligence gave every background command a unique name, and Plasma keeps each name forever, so `plasmashell` slowed down until it stalled for over a second at every poll. Command names are now reused through `shared/CommandSlots.js`.
- **Lost clicks with two screens:** identical commands sent at the same moment from two instances of a widget (for example mute in both Control Centers) were merged into one; each now runs.
- **Dynamic Island popup opened on the wrong screen the first time:** on its first show Qt moved the LayerShell window to the screen at `0,0` because it had no position yet; `openFromAnchor` now sets `x` and `y` to the target screen's `virtualX` and `virtualY`.
- **Full-screen overlays opened on the wrong screen:** Notification Center, Visual Intelligence and the Dock app grid had no size or position before their first show, so Qt centred them on the screen at `0,0`, and the Dock's `resolveDockScreen()` returned `undefined` for `PanelView`; all three now set `width`, `height`, `x` and `y` from the target screen before showing, and the Dock falls back to `root.screenGeometry` centre lookup.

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
