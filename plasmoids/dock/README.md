# Widget C — Floating Dock (`com.macosglass.dock`)

**Status:** Implemented (`v0.1.0`) — Phase 3 of `macos-plasma-suite`.

A **macOS-inspired Liquid Glass Floating Dock** Plasmoid for KDE Plasma 6 (Wayland), running 100% in user-space using native `org.kde.taskmanager` (`TasksModel`) and `../../shared/` Liquid Glass components.

## Highlights
- **Parabolic Hover Magnification:**
  - Smooth cosine-squared wave curve (`DockMath.computeScale`) computed against deterministic rest coordinates (`restCenterX`), with vertical lift and launch bounce animation.
- **Native Task Management & Indicators:**
  - Powered by `TaskManager.TasksModel` with manual ordering, grouped windows, running/active/multi-window pill indicators, and attention pulses.
  - Right-click context menu (`DockMenu.qml`) with per-window switcher/closer for grouped apps, **New Window**, **Keep in Dock / Remove from Dock**, **Move Left / Right**, **Minimize**, and **Quit**.
- **Floating Liquid Glass Tooltips & Utilities:**
  - Crisp Wayland tooltip surface (`DockTooltip.qml`) that never clips at the panel boundary.
  - Optional **Launchpad** (KWin Mission Control `Overview`), **Downloads**, and live **Trash** utility icons (`contents/code/trash_helper.py`), separated by hairline dividers.
- **2 Backdrop Modes:**
  - **Real KWin Blur Pill (`0`):** Hooks into the floating Plasma bottom panel (`PanelGlassBackdrop`) for real KWin blur behind the pill.
  - **Pop-Out Glass Capsule (`1`):** Hides the outer Plasma panel background so zoomed icons pop cleanly above the top edge of the inner glass shelf.

## Sandbox Preview & Safe Layout Sync
```bash
# Tier 1 isolated preview
./scripts/preview.sh dock

# Tier 2 full 3-widget nested KDE Plasma desktop
./scripts/sandbox-desktop.sh --reset --with-app

# Inspect bottom panel layout sync (read-only)
./scripts/apply-dock-layout.sh --dry-run
```
