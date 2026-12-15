## Summary

<!-- Briefly describe what this PR changes and why. -->

## Affected Components

- [ ] `[A]` `com.macosglass.topbar`
- [ ] `[B]` `com.macosglass.controlcenter`
- [ ] `[C]` `com.macosglass.dock` / `dock-pin-bridge`
- [ ] `[D]` `com.macosglass.island`
- [ ] `[E]` `com.macosglass.notifications`
- [ ] `[F]` `com.macosglass.visualintelligence`
- [ ] `shared/` tokens & components
- [ ] `scripts/` / `public/` / `docs/`

## Verification Checklist

- [ ] Ran `./scripts/sync-shared.sh all` (if `shared/` changed)
- [ ] Tested safely in `./scripts/preview.sh` or `./scripts/sandbox-desktop.sh`
- [ ] Verified Dark & Light mode appearance with zero QML errors or binding loops in `plasmashell` logs
- [ ] Verified no destructive edits or leftover temporary files
