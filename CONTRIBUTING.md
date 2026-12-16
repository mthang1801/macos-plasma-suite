# Contributing to macOS Liquid Glass Plasma Suite

Thank you for helping improve **macOS Liquid Glass Plasma Suite**! Everything in this project runs in **user-space** (QML/JS, Plasma 6 APIs, and stdlib Python helpers) without modifying OS system files.

## Safe Development Workflow (Sandbox First)

Always test widget and theme changes inside an isolated sandbox before touching a live desktop:

1. **Sync shared QML/JS tokens** whenever you edit files under `shared/`:
   ```bash
   ./scripts/sync-shared.sh all
   ```
2. **Tier 1 preview (single widget in `plasmawindowed`):**
   ```bash
   ./scripts/preview.sh topbar
   ./scripts/preview.sh controlcenter
   ```
3. **Tier 2 isolated full desktop (`kwin_wayland` + `plasmashell`):**
   ```bash
   ./scripts/sandbox-desktop.sh --with-app
   # Test Light mode or Linux mount-namespace isolation:
   ./scripts/sandbox-desktop.sh --light --bwrap --reset
   ```

### Notification click regression check

Start `./scripts/sandbox-desktop.sh --with-app` and run this in the nested Konsole with a version of `notify-send` that supports `--action`.

```bash
for item in first second third; do
    (action=$(notify-send -a DrawerTest -t 0 -A default=Open -A delete=Delete "$item" "Test message")
     printf '%s -> %s\n' "$item" "$action") &
    sleep 0.2
done
```

Open the clock drawer and expand **DrawerTest**. Neither step should print a result. Click the body of **first** and check for exactly `first -> default` and a closed drawer. Reopen it and press **Delete** on **second**. Only `second -> delete` should print. Dismiss **third** with × and check that its action is empty. Repeat with the slide drawer disabled to exercise the Plasma popup.

## KDE Plasma 6 / Qt 6 QML Guidelines

- **Integer pixel sizes:** Keep `font.pixelSize` an integer expression (`Math.round(...)`) to avoid Qt 6 QML warnings.
- **Layout safety:** Never assign `implicitWidth` or `implicitHeight` directly on `QtQuick.Controls.Label`; use `Layout.preferredWidth` / `Layout.maximumWidth` or container wrappers instead.
- **Inheritance hygiene:** Avoid redeclaring properties already defined on shared bases (`GlassSurface`, `GlassTile`).
- **Keep scripts idempotent:** Shell installers (`scripts/*.sh`) use `set -euo pipefail`, support `--dry-run`, and create timestamped backups before altering `~/.config/`.

## Commit Convention & Pull Requests

- Use [Conventional Commits](https://www.conventionalcommits.org/): e.g. `feat(island): ...`, `fix(controlcenter): ...`, `docs(readme): ...`.
- Target small, focused pull requests and verify zero QML warnings or binding loops in sandbox `plasmashell` logs before submitting.
