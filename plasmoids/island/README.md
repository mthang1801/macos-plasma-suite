# macOS 27 Dynamic Island (`com.macosglass.island`)

Adaptive Liquid Glass Live Activity capsule for KDE Plasma 6 (Wayland), designed for the center zone of the Top Panel (`--mode 3zone --middle island`).

## 4 Core Modules
1. **Now Playing (`NowPlayingModule.qml`):** Album artwork, 3-bar equalizer visualizer, interactive seekbar, MPRIS2 transport controls, and multi-player switching.
2. **Privacy Live Badge (`PrivacyModule.qml`):** Real-time PipeWire / v4l2 detection for Microphone (Amber), Camera (Green), Screen Recording (Red), and System Audio Capture (Purple), showing the active application name.
3. **Quick Timer / Pomodoro (`TimerModule.qml`):** 1-click duration presets (`5m`, `10m`, `15m`, `25m`, `45m`), Focus/Break cycles, `+1m` / `+5m` adjustments, and desktop notifications.
4. **File Drop Shelf (`DropShelfModule.qml`):** Drag files onto the Dynamic Island top pill or popup drop zone to hold them across windows/workspaces, preview thumbnails/sizes, open/reveal in Dolphin, or drag individual/all files back out.

## Multi-Activity Split Pill
When 2 or more Live Activities are active simultaneously (for example Privacy + Media, or Timer + Shelf), the capsule splits cleanly into a primary pill plus a secondary quick-jump badge.

