# Widget B — Control Center (`com.macosglass.controlcenter`)

**Status:** Implemented (`v0.1.0`) — Phase 2 of `macos-plasma-suite`.

A **macOS 26 Tahoe-inspired Liquid Glass Control Center** Plasmoid for KDE Plasma 6 (Wayland), running 100% in user-space with native Plasma 6 modules and lightweight PipeWire/D-Bus Python helpers.

## Highlights
- **Top `System Services` Pill & Panel Privacy Indicator:**
  - Embedded `contents/code/system_services_probe.py` inspects active PipeWire streams (`pw-dump`), `/dev/video*` handles, KWin Night Light, Power/Sleep inhibitions, and GeoClue2.
  - Displays a live priority-colored dot on the panel icon (**Green**: Camera, **Orange**: Microphone, **Purple**: Screen/System Audio Capture, **Blue**: Location/Preventing Sleep) and tracks per-session recent activity in a clickable drawer.
- **Tahoe Floating Liquid Glass Layout:**
  - Stacked **Focus (Do Not Disturb)** & **Wi-Fi** `2×1` hero pills beside a `2×2` **Now Playing** MPRIS card.
  - Full-width **Display** & **Sound** capsule sliders with **Night Light** and **Sound Output** (`audio_bridge.py` / PipeWire) circular accessory buttons.
  - Customizable 4-column grid mixing `2×1` pills and `1×1` circles (Bluetooth, Overview (Mission Control), Night Light, Keep Awake, Mic Mute, Power Mode, Screenshot, Calculator, Settings, Lock Screen, Battery).
- **Inline `Edit Controls`:** Toggle, reorder, resize (`1×1` ↔ `2×1`), remove, or add custom shell-command shortcut controls directly inside the popup.
- **2 Backdrop Modes:** **Tahoe Floating Bubbles** (no rectangular outer blur box) and **Frosted Blur Sheet** (real KWin backdrop blur behind tiles).
