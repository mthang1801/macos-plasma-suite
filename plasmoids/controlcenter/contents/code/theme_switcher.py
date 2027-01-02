#!/usr/bin/env python3
"""Dock-safe macOS Sequoia/Tahoe Light <-> Dark theme switcher for KDE Plasma 6."""

from __future__ import annotations

import argparse
import configparser
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any


def config_dir() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))


def data_dir() -> Path:
    return Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local/share"))


def themes_dir() -> Path:
    return Path.home() / ".themes"


def icons_dir() -> Path:
    return Path.home() / ".icons"


def read_ini(path: Path) -> configparser.RawConfigParser:
    cfg = configparser.RawConfigParser()
    cfg.optionxform = str
    if path.exists():
        cfg.read(path, encoding="utf-8")
    return cfg


def write_ini(path: Path, cfg: configparser.RawConfigParser) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        cfg.write(fh, space_around_delimiters=False)


def set_ini_key(cfg: configparser.RawConfigParser, section: str, key: str, value: str) -> None:
    if not cfg.has_section(section):
        cfg.add_section(section)
    cfg.set(section, key, value)


def find_qdbus() -> str | None:
    return shutil.which("qdbus-qt6") or shutil.which("qdbus6") or shutil.which("qdbus")


def resolve_aurorae_library() -> str:
    for base in ("/usr/lib64/qt6/plugins/org.kde.kdecoration3", "/usr/lib/qt6/plugins/org.kde.kdecoration3"):
        if (Path(base) / "org.kde.kwin.aurorae.v2.so").is_file():
            return "org.kde.kwin.aurorae.v2"
    for base in ("/usr/lib64/qt6/plugins/org.kde.kdecoration3", "/usr/lib/qt6/plugins/org.kde.kdecoration3"):
        if (Path(base) / "org.kde.kwin.aurorae.so").is_file():
            return "org.kde.kwin.aurorae"
    return "org.kde.kwin.aurorae.v2"


def detect_current_mode() -> str:
    cdir = config_dir()
    kde = read_ini(cdir / "kdeglobals")

    scheme = kde.get("General", "ColorScheme", fallback="").strip()
    if scheme:
        low = scheme.lower()
        if "light" in low:
            return "light"
        if "dark" in low:
            return "dark"

    bg = kde.get("Colors:Window", "BackgroundNormal", fallback="").strip()
    if bg:
        parts = [int(p.strip()) for p in bg.split(",")[:3] if p.strip().isdigit()]
        if len(parts) == 3:
            lum = 0.299 * parts[0] + 0.587 * parts[1] + 0.114 * parts[2]
            return "light" if lum >= 128 else "dark"

    pla = read_ini(cdir / "plasmarc")
    pname = pla.get("Theme", "name", fallback="").strip().lower()
    if "light" in pname:
        return "light"
    return "dark"


def resolve_first_file(candidates: list[Path]) -> Path | None:
    for p in candidates:
        if p.is_file():
            return p
    return None


def resolve_first_dir(candidates: list[Path]) -> Path | None:
    for p in candidates:
        if p.is_dir():
            return p
    return None


def resolve_assets(mode: str, style_opt: str, cursor_opt: str) -> dict[str, Any]:
    ddir = data_dir()
    udir = icons_dir()
    tdir = themes_dir()
    is_dark = mode == "dark"

    # Color scheme
    pref_scheme = "MacSequoiaDark" if is_dark else "MacSequoiaLight"
    fb_scheme = "BreezeDark" if is_dark else "BreezeLight"
    pref_colors = resolve_first_file([
        ddir / "color-schemes" / f"{pref_scheme}.colors",
        Path(f"/usr/share/color-schemes/{pref_scheme}.colors"),
    ])
    fb_colors = resolve_first_file([
        ddir / "color-schemes" / f"{fb_scheme}.colors",
        Path(f"/usr/share/color-schemes/{fb_scheme}.colors"),
    ])
    color_scheme = pref_scheme if pref_colors else fb_scheme
    colors_file = pref_colors or fb_colors

    # Plasma desktop theme
    pref_plasma = "MacSequoia-Dark" if is_dark else "MacSequoia-Light"
    fb_plasma = "breeze-dark" if is_dark else "breeze-light"
    pref_plasma_dir = resolve_first_dir([
        ddir / "plasma/desktoptheme" / pref_plasma,
        Path(f"/usr/share/plasma/desktoptheme/{pref_plasma}"),
    ])
    plasma_theme = pref_plasma if pref_plasma_dir else fb_plasma

    # LookAndFeel metadata (recorded cleanly without invoking plasma-apply-lookandfeel -a)
    pref_laf = f"com.github.vinceliuice.MacSequoia-{'Dark' if is_dark else 'Light'}"
    fb_laf = "org.kde.breezedark.desktop" if is_dark else "org.kde.breeze.desktop"
    laf_dir = resolve_first_dir([
        ddir / "plasma/look-and-feel" / pref_laf,
        Path(f"/usr/share/plasma/look-and-feel/{pref_laf}"),
    ])
    laf_pkg = pref_laf if laf_dir else fb_laf

    # Icon theme
    pref_icon = "MacTahoe-dark" if is_dark else "MacTahoe-light"
    fb_icon = "breeze-dark" if is_dark else "breeze"
    icon_dir = resolve_first_dir([
        ddir / "icons" / pref_icon,
        udir / pref_icon,
        Path(f"/usr/share/icons/{pref_icon}"),
    ])
    icon_theme = pref_icon if icon_dir else fb_icon

    # Cursor theme
    if cursor_opt == "keep":
        kcm = read_ini(config_dir() / "kcminputrc")
        cursor_theme = kcm.get("Mouse", "cursorTheme", fallback="") or "breeze_cursors"
    elif cursor_opt == "whitesur":
        cursor_theme = "WhiteSur-cursors"
    else:
        has_mactahoe_cur = resolve_first_dir([
            ddir / "icons" / pref_icon / "cursors",
            udir / pref_icon / "cursors",
        ])
        if has_mactahoe_cur:
            cursor_theme = pref_icon
        elif resolve_first_dir([ddir / "icons/WhiteSur-cursors", udir / "WhiteSur-cursors"]):
            cursor_theme = "WhiteSur-cursors"
        else:
            cursor_theme = "breeze_cursors"

    # Aurorae decoration
    aurorae_name = f"MacSequoia-{'Dark' if is_dark else 'Light'}"
    aurorae_dir = resolve_first_dir([
        ddir / "aurorae/themes" / aurorae_name,
        Path(f"/usr/share/aurorae/themes/{aurorae_name}"),
    ])
    aurorae_theme = f"__aurorae__svg__{aurorae_name}" if aurorae_dir else ""

    # Widget style
    widget_style = ""
    if style_opt == "darkly":
        widget_style = "Darkly"
    elif style_opt == "kvantum":
        widget_style = "kvantum"
    elif style_opt == "breeze":
        widget_style = "Breeze"

    # Kvantum, GTK, Wallpaper
    kv_theme = "MacSequoiaDark" if is_dark else "MacSequoia"
    gtk_theme = "MacTahoe-Dark" if is_dark else "MacTahoe-Light"
    gtk_dir = resolve_first_dir([
        tdir / gtk_theme,
        Path(f"/usr/share/themes/{gtk_theme}"),
    ])
    wall_rel = (
        "Plasma-Tahoe/contents/images_dark/3840x2160.jpg"
        if is_dark
        else "Plasma-Tahoe/contents/images/3840x2160.jpg"
    )
    wallpaper = resolve_first_file([
        ddir / "wallpapers" / wall_rel,
        Path("/usr/share/wallpapers") / wall_rel,
    ])

    return {
        "mode": mode,
        "colorScheme": color_scheme,
        "colorsFile": str(colors_file) if colors_file else "",
        "plasmaTheme": plasma_theme,
        "plasmaThemeDir": str(pref_plasma_dir) if pref_plasma_dir else "",
        "lookAndFeelPackage": laf_pkg,
        "iconTheme": icon_theme,
        "cursorTheme": cursor_theme,
        "auroraeTheme": aurorae_theme,
        "widgetStyle": widget_style,
        "kvantumTheme": kv_theme,
        "gtkTheme": gtk_theme if gtk_dir else "",
        "gtkDir": str(gtk_dir) if gtk_dir else "",
        "wallpaper": str(wallpaper) if wallpaper else "",
    }


def merge_colors_into_kdeglobals(colors_file: str, kde_path: Path) -> None:
    if not colors_file or not os.path.isfile(colors_file):
        return
    src = read_ini(Path(colors_file))
    dst = read_ini(kde_path)
    for sec in src.sections():
        if sec.startswith("Colors:") or sec.startswith("ColorEffects:") or sec == "WM":
            if not dst.has_section(sec):
                dst.add_section(sec)
            for k, v in src.items(sec):
                dst.set(sec, k, v)
    write_ini(kde_path, dst)


def run_quiet_cli(cmd: list[str], timeout: float = 5.0) -> bool:
    try:
        proc = subprocess.run(
            cmd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=timeout,
            check=False,
        )
        return proc.returncode == 0
    except Exception:
        return False


def evaluate(js: str, mark: str) -> int:
    """Runs a script in plasmashell: the number it printed after the mark."""
    qdbus_bin = find_qdbus()
    if not qdbus_bin:
        return 0
    try:
        proc = subprocess.run(
            [qdbus_bin, "org.kde.plasmashell", "/PlasmaShell", "org.kde.PlasmaShell.evaluateScript", js],
            capture_output=True,
            text=True,
            timeout=5.0,
            check=False,
        )
        for line in proc.stdout.splitlines():
            if line.startswith(mark):
                return int(line.split("|", 1)[1])
    except Exception:
        pass
    return 0


# The same as agent/src/theme/wallpaper.js.
WALLPAPER_JS = r"""
// Only a desktop that shows one of the pair gets the other: a picture of the user's own stays.
const all = desktops();
let changed = 0;
for (let i = 0; i < all.length; ++i) {
    const desktop = all[i];
    if (String(desktop.wallpaperPlugin) !== "org.kde.image") continue;
    desktop.currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    if (!/\/wallpapers\/Plasma-Tahoe(\/|$)/.test(String(desktop.readConfig("Image")))) continue;
    desktop.writeConfig("Image", @URL@);
    try { desktop.reloadConfig(); } catch (e) {}
    changed += 1;
}
print("__WALLPAPER__|" + changed);
"""


def switch_wallpaper(url: str) -> int:
    return evaluate(WALLPAPER_JS.replace("@URL@", json.dumps(url)), "__WALLPAPER__|")


def sync_glass_auto_tint() -> int:
    js = """
const TARGETS = {
    "com.macosglass.topbar": true,
    "com.macosglass.controlcenter": true,
    "com.macosglass.dock": true,
    "com.macosglass.island": true,
    "com.macosglass.notifications": true,
    "com.macosglass.visualintelligence": true
};
let updated = 0;
function applyList(ws) {
    if (!ws) return;
    for (let i = 0; i < ws.length; ++i) {
        const w = ws[i];
        if (!TARGETS[String(w.type)]) continue;
        w.currentConfigGroup = ["General"];
        w.writeConfig("glassTintMode", 0);
        try { w.reloadConfig(); } catch (e) {}
        updated += 1;
    }
}
const ps = panels();
for (let p = 0; p < ps.length; ++p) applyList(ps[p].widgets());
const ds = desktops();
for (let d = 0; d < ds.length; ++d) applyList(ds[d].widgets());
print("__AUTO_TINT__|" + updated);
"""
    return evaluate(js, "__AUTO_TINT__|")


def apply_mode(
    target_mode: str,
    *,
    keep_wallpaper: bool = False,
    no_glass_sync: bool = False,
    style_opt: str = "keep",
    cursor_opt: str = "auto",
    dry_run: bool = False,
) -> dict[str, Any]:
    prev_mode = detect_current_mode()
    assets = resolve_assets(target_mode, style_opt, cursor_opt)
    if dry_run:
        return {
            "ok": True,
            "dryRun": True,
            "previous": prev_mode,
            "mode": target_mode,
            **assets,
        }

    cdir = config_dir()
    kde_path = cdir / "kdeglobals"
    plasmarc_path = cdir / "plasmarc"
    kcminput_path = cdir / "kcminputrc"
    kwin_path = cdir / "kwinrc"
    kv_path = cdir / "Kvantum/kvantum.kvconfig"

    # 1. Ensure MacSequoia desktoptheme contains colors file for KSvg monochrome tray tinting
    if assets["plasmaThemeDir"] and assets["colorsFile"]:
        pt_colors = Path(assets["plasmaThemeDir"]) / "colors"
        if not pt_colors.exists():
            try:
                shutil.copy2(assets["colorsFile"], pt_colors)
            except Exception:
                pass

    # 2. Run Plasma live CLI appliers first so kded6/Qt emit immediate live palette & theme signals
    if shutil.which("plasma-apply-colorscheme"):
        run_quiet_cli(["plasma-apply-colorscheme", assets["colorScheme"]])
    if shutil.which("plasma-apply-desktoptheme"):
        run_quiet_cli(["plasma-apply-desktoptheme", assets["plasmaTheme"]])
    if shutil.which("plasma-apply-cursortheme") and assets["cursorTheme"]:
        run_quiet_cli(["plasma-apply-cursortheme", assets["cursorTheme"]])

    # 3. Explicitly merge & persist all XDG INI keys (prevents XDG_CONFIG_DIRS elision)
    merge_colors_into_kdeglobals(assets["colorsFile"], kde_path)
    kde = read_ini(kde_path)
    set_ini_key(kde, "General", "ColorScheme", assets["colorScheme"])
    set_ini_key(kde, "Icons", "Theme", assets["iconTheme"])
    set_ini_key(kde, "KDE", "LookAndFeelPackage", assets["lookAndFeelPackage"])
    if assets["widgetStyle"]:
        set_ini_key(kde, "KDE", "widgetStyle", assets["widgetStyle"])
    write_ini(kde_path, kde)

    pla = read_ini(plasmarc_path)
    set_ini_key(pla, "Theme", "name", assets["plasmaTheme"])
    write_ini(plasmarc_path, pla)

    if assets["cursorTheme"]:
        kcm = read_ini(kcminput_path)
        set_ini_key(kcm, "Mouse", "cursorTheme", assets["cursorTheme"])
        if not kcm.get("Mouse", "cursorSize", fallback="").strip():
            set_ini_key(kcm, "Mouse", "cursorSize", "24")
        write_ini(kcminput_path, kcm)

    kwin = read_ini(kwin_path)
    set_ini_key(kwin, "org.kde.kdecoration2", "ButtonsOnLeft", "XIA")
    set_ini_key(kwin, "org.kde.kdecoration2", "ButtonsOnRight", "")
    if assets["auroraeTheme"]:
        set_ini_key(kwin, "org.kde.kdecoration2", "library", resolve_aurorae_library())
        set_ini_key(kwin, "org.kde.kdecoration2", "theme", assets["auroraeTheme"])
    write_ini(kwin_path, kwin)

    if kv_path.parent.is_dir():
        kv = read_ini(kv_path)
        set_ini_key(kv, "General", "theme", assets["kvantumTheme"])
        write_ini(kv_path, kv)

    # Preserve Darkly solid Dolphin background
    darkly_path = cdir / "darklyrc"
    if darkly_path.exists():
        drk = read_ini(darkly_path)
        set_ini_key(drk, "Style", "TransparentDolphinView", "false")
        set_ini_key(drk, "Style", "DolphinViewOpacity", "100")
        write_ini(darkly_path, drk)

    # 4. Sync GTK 3/4 themes & CSS links
    if assets["gtkDir"]:
        gtk4_src = Path(assets["gtkDir"]) / "gtk-4.0"
        gtk4_dst = cdir / "gtk-4.0"
        gtk4_dst.mkdir(parents=True, exist_ok=True)
        if gtk4_src.is_dir():
            for asset in ("assets", "gtk.css", "gtk-dark.css"):
                s = gtk4_src / asset
                d = gtk4_dst / asset
                if s.exists():
                    if d.is_symlink() or d.is_file():
                        d.unlink()
                    elif d.is_dir():
                        shutil.rmtree(d)
                    d.symlink_to(s)
        prefer_dark = "1" if target_mode == "dark" else "0"
        font_name = "SF Pro Display 10"
        existing_gtk3 = read_ini(cdir / "gtk-3.0/settings.ini")
        if existing_gtk3.has_option("Settings", "gtk-font-name"):
            font_name = existing_gtk3.get("Settings", "gtk-font-name")
        for gver in ("gtk-3.0", "gtk-4.0"):
            gcfg = read_ini(cdir / gver / "settings.ini")
            set_ini_key(gcfg, "Settings", "gtk-theme-name", assets["gtkTheme"])
            set_ini_key(gcfg, "Settings", "gtk-icon-theme-name", assets["iconTheme"])
            set_ini_key(gcfg, "Settings", "gtk-cursor-theme-name", assets["cursorTheme"])
            set_ini_key(gcfg, "Settings", "gtk-cursor-theme-size", "24")
            set_ini_key(gcfg, "Settings", "gtk-font-name", font_name)
            set_ini_key(gcfg, "Settings", "gtk-application-prefer-dark-theme", prefer_dark)
            write_ini(cdir / gver / "settings.ini", gcfg)

    # 5. Reconfigure KWin
    qdbus_bin = find_qdbus()
    if qdbus_bin:
        run_quiet_cli([qdbus_bin, "org.kde.KWin", "/KWin", "reconfigure"])

    # 6. Switch Plasma-Tahoe Light/Dark wallpaper where a desktop shows it
    wallpaper_applied = False
    if (not keep_wallpaper) and assets["wallpaper"] and qdbus_bin:
        ping = run_quiet_cli([qdbus_bin, "org.kde.plasmashell", "/PlasmaShell", "org.freedesktop.DBus.Peer.Ping"])
        if ping:
            wallpaper_applied = switch_wallpaper("file://" + assets["wallpaper"]) > 0

    # 7. Sync suite widgets to glassTintMode=0 (Auto: Follow Theme) so all 6 flip cleanly
    widgets_synced = 0
    if not no_glass_sync:
        widgets_synced = sync_glass_auto_tint()

    return {
        "ok": True,
        "dryRun": False,
        "previous": prev_mode,
        "mode": target_mode,
        "wallpaperApplied": wallpaper_applied,
        "widgetsSynced": widgets_synced,
        **assets,
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Dock-safe macOS Light/Dark mode switcher for KDE Plasma 6")
    parser.add_argument("action", nargs="?", default="status", choices=["status", "dark", "light", "toggle"])
    parser.add_argument("--keep-wallpaper", action="store_true")
    parser.add_argument("--no-glass-sync", action="store_true")
    parser.add_argument("--style", default="keep", choices=["keep", "darkly", "kvantum", "breeze"])
    parser.add_argument("--cursor", default="auto", choices=["keep", "auto", "mactahoe", "whitesur"])
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args(argv[1:])

    cur = detect_current_mode()
    if args.action == "status":
        assets = resolve_assets(cur, args.style, args.cursor)
        print(json.dumps({"ok": True, "mode": cur, **assets}, separators=(",", ":")))
        return 0

    target = ("light" if cur == "dark" else "dark") if args.action == "toggle" else args.action
    res = apply_mode(
        target,
        keep_wallpaper=args.keep_wallpaper,
        no_glass_sync=args.no_glass_sync,
        style_opt=args.style,
        cursor_opt=args.cursor,
        dry_run=args.dry_run,
    )
    print(json.dumps(res, separators=(",", ":")))
    return 0 if res.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))

