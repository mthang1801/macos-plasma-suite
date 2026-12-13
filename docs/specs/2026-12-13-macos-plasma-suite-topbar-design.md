# Design Spec — `macos-plasma-suite` & Widget A (`com.macosglass.topbar`)

- **Date:** 2026-12-13
- **Target Platform:** KDE Plasma 6.7+ (Wayland, Fedora Linux 43, pure user-space QML/JS)
- **Repository:** `/home/mvt/Repositories/KDE/macos-plasma-suite`

## 1. Monorepo Architecture

The suite consists of 3 independent KDE Plasma 6 applets (`Plasma/Applet`) organized inside one monorepo so they share a single Liquid Glass-inspired design system without requiring root access, OS package changes, or custom `QML_IMPORT_PATH` configuration:

- `shared/` — Canonical Liquid Glass tokens and reusable QML primitives (`GlassTokens`, `GlassSurface`, `GlassPill`, `GlassMenuItem`, `GlassDivider`, `PanelGlassBackdrop`).
- `plasmoids/topbar/` — **Phase 1 (Implemented):** `com.macosglass.topbar` — Unified macOS-inspired System Logo Menu + bold Active Application Menu pill + Hybrid Global App Menu (`File / Edit / View / Window / Help`).
- `plasmoids/controlcenter/` — **Phase 2 (Planned):** `com.macosglass.controlcenter` — Quick Control Center popup.
- `plasmoids/dock/` — **Phase 3 (Planned):** `com.macosglass.dock` — Floating bottom Dock with hover magnification and running indicators.

At build/install/preview time, `scripts/sync-shared.sh` copies `shared/` into `plasmoids/<widget>/contents/ui/shared/` (gitignored), ensuring every installed plasmoid is completely self-contained.

## 2. Liquid Glass-Inspired Design Approach

Instead of modifying `kwin_wayland` with compiled C++ compositor effects for pixel refraction, the suite implements **Frosted Specular Glass** purely in user-space QML:

1. **KWin Blur Backdrop:** Relies on Plasma's built-in `PlasmaCore.Types.DefaultBackground` and KWin's enabled blur plugin.
2. **Adaptive CSS-Opacity Tint:** `GlassTokens` binds a `SystemPalette` (`QtObject` singleton) to compute `isDark` luminance and supports 4 tint modes (`Auto`, `Clear Neutral`, `Dark Smoked`, `Light Frosted`) plus explicit CSS-like `panelSurfaceFill` / `surfaceFill` opacity overrides so background colors pass through cleanly without whitewashing.
3. **Panel & Popup Native Backdrop Integration:** `PanelGlassBackdrop` (for `Panel.qml`) and `TopBarPopup`'s `DialogBackground` hook bind Plasma's underlying `FrameSvgItem` `opacity` to `0` while keeping `visible: true` so KWin Blur remains active over the exact window/panel mask, replacing the opaque theme skin with `GlassSurface` (with clean `Binding.RestoreBindingOrValue` teardown).
4. **Dual Specular Rim + Pointer Sheen:** `GlassSurface` layers a translucent gradient body, subtle outer hairline border, bright top/bottom specular rims (or a flush 1px bottom specular hairline when docked full-width), and an optional pointer-following sheen via `HoverHandler`.
5. **Fluid Spring Motion:** `GlassPill` and `GlassMenuItem` animate hover fills, rim highlights, and tactile press scales cleanly (`110ms–220ms`).
6. **Intensity & Opacity Controls:** `0 = Subtle`, `1 = Balanced`, `2 = Vivid` specular presets plus independent `panelOpacity` (`0–70%`) and `menuOpacity` (`10–80%`) sliders.

## 3. Widget A Architecture (`com.macosglass.topbar`)

### Components
- **`ActiveWindowTracker.qml`**: Wraps `TaskManager.TasksModel` (filtered by current virtual desktop & activity, grouping disabled) to track the active window's `AppName`, `display` title, `AppId`, icon, `ApplicationMenuServiceName` / `ApplicationMenuObjectPath`, `LauncherUrlWithoutIcon`, and window capability/state flags (`IsClosable`, `IsMaximizable`, `IsMinimizable`, `IsFullScreenable`, `IsVirtualDesktopsChangeable`, `IsMaximized`, `IsFullScreen`, `IsKeepAbove`, `IsOnAllVirtualDesktops`, `CanLaunchNewInstance`).
  - **Wayland Focus-Loss Caching:** Clicking or hovering the Top Bar shifts Wayland focus to `plasmashell` or temporarily clears `TasksModel.activeTask`. Binding `freezeUpdates: root.expanded || root.compactHovered` caches `targetIndex` and `targetWinIdList` (ignoring `org.kde.plasmashell` / `Plasma`), keeping the displayed app name and menu bar stable and ensuring window actions operate on the intended application.
- **`contents/code/appmenu_bridge.py` & `AppMenuController.qml`**: User-space `Gio.DBusConnection` + `.desktop` bridge powering the Hybrid Global Menu:
  - **Native DBusMenu Mode:** When an app exports `com.canonical.dbusmenu` (KDE/Qt, GTK3 via `gmenudbusmenuproxy`, Electron native menu), fetches `GetLayout` / `AboutToShow` menus & submenus and dispatches `Event("clicked")` triggers cleanly.
  - **Smart Fallback Mode:** When an app does not export DBusMenu (Chrome, Firefox, Antigravity IDE / VS Code custom titlebar, GTK4/libadwaita), builds `File` (New Window, parsed `[Desktop Action ...]` entries, Quit), `Window` (Minimize, Maximize/Restore, Full Screen, Keep Above, All Desktops, Move, Resize), and `Help` (App info, System Monitor, About This System) with zero synthetic keystroke hacks.
- **`TopBarCompact.qml`**: Panel representation featuring the System Logo `GlassPill`, bold Active Application `GlassPill`, and dynamic `topMenus` `GlassPill` row (`File`, `Edit`, `View`…). Supports continuous macOS-style hover-switching across all pills while the popup is expanded.
- **`TopBarPopup.qml`**: Uses Plasma's `fullRepresentation` (with dynamic `visualParent` binding onto the active pill so the popup anchors directly beneath Logo, App Name, File, Edit, etc.), supporting System Menu, Quick App Menu, and scrollable Global App Menu + multi-level submenus.
- **Sandbox Dry-Run Protection (`MACOS_GLASS_SANDBOX=1`):** When launched inside the test sandboxes, `TopBarPopup` shows a subtle `SANDBOX MODE` indicator and intercepts session actions (`Sleep`, `Restart`, `Shut Down`, `Lock Screen`, `Log Out`) as dry-run notifications instead of affecting the host session.
- **Settings (`configGeneral.qml` + `main.xml`):** Logo icon preset / custom override, desktop fallback label, max app name width, hover-switch toggle, menu icon toggle, unified Global App Menu & Smart Fallback toggles, max top-level menus, parent panel glass toggle, tint mode selector, panel/menu CSS-opacity sliders, and Liquid Glass specular intensity selector.

## 4. Safe Sandbox Workflows

- **Tier 1 (`scripts/preview.sh topbar`):** Syncs `shared/`, installs into `.sandbox/tier1/data` via `kpackagetool6`, and opens `plasmawindowed com.macosglass.topbar` over a vibrant gradient preview backdrop with isolated `XDG_*` directories and `MACOS_GLASS_SANDBOX=1`. Does not touch `~/.local/share/plasma/plasmoids`.
- **Tier 2 (`scripts/sandbox-desktop.sh`):** Launches a nested `kwin_wayland` window with an isolated `dbus-run-session`, sandboxed `HOME`/`XDG_*` paths (optionally wrapped with `bwrap` via `--bwrap`), KWin blur enabled, default Breeze Dark theme (or `--light` for Breeze Light), and a sandboxed `plasmashell` pre-configured via Plasma scripting with a Top Panel (`com.macosglass.topbar`, `org.kde.plasma.panelspacer`, `org.kde.plasma.systemtray`, `org.kde.plasma.digitalclock`).

