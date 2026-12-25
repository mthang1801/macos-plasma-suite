#!/usr/bin/env python3
"""theme.py HOME REPO dark|light: the suite's theme in a private home, as
scripts/setup-macos-theme.sh sets it, from the archives in public/.

It only writes files below HOME; no program of any session is asked anything.
"""
import configparser
import os
import sys
import zipfile

import keymap

home, repo, mode = sys.argv[1], sys.argv[2], sys.argv[3]
dark = mode == "dark"
data, config = home + "/.local/share", home + "/.config"
os.makedirs(config, exist_ok=True)
os.makedirs(home + "/Downloads", exist_ok=True)  # where the tab's save dialog starts


def unpack(archive, where, keep=lambda name: True):
    with zipfile.ZipFile(repo + "/public/" + archive) as z:
        for info in z.infolist():
            if not keep(info.filename):
                continue
            target = os.path.join(where, info.filename)
            if not os.path.realpath(target).startswith(os.path.realpath(where) + os.sep):
                continue
            if (info.external_attr >> 16) & 0o170000 == 0o120000:  # a link in the archive
                os.makedirs(os.path.dirname(target), exist_ok=True)
                if not os.path.lexists(target):
                    os.symlink(z.read(info).decode(), target)
            else:
                z.extract(info, where)


unpack("plasma6macos-plasma-theme.zip", data)
unpack("plasma6macos-icons.zip", data + "/icons")
unpack("plasma6macos-wallpapers.zip", data + "/wallpaper-archive")


def ini(path):
    parser = configparser.RawConfigParser()
    parser.optionxform = str
    parser.read(path, encoding="utf-8")
    return parser


def save(parser, path):
    with open(path, "w", encoding="utf-8") as f:
        parser.write(f, space_around_delimiters=False)


def write(name, groups):
    parser = ini(config + "/" + name)
    for group, values in groups.items():
        if not parser.has_section(group):
            parser.add_section(group)
        for key, value in values.items():
            parser.set(group, key, value)
    save(parser, config + "/" + name)


suffix = "Dark" if dark else "Light"
icons = "MacTahoe-dark" if dark else "MacTahoe-light"
scheme = "MacSequoia" + suffix
colors = ini(data + "/color-schemes/" + scheme + ".colors")
# A Plasma style without colours of its own would not tint the panel icons.
for tone in ("Dark", "Light"):
    style = data + "/plasma/desktoptheme/MacSequoia-" + tone
    source = data + "/color-schemes/MacSequoia" + tone + ".colors"
    if os.path.isdir(style) and not os.path.exists(style + "/colors"):
        with open(source, "rb") as a, open(style + "/colors", "wb") as b:
            b.write(a.read())

groups = {s: dict(colors.items(s)) for s in colors.sections()
          if s.startswith(("Colors:", "ColorEffects:")) or s == "WM"}
groups.update({"General": {"ColorScheme": scheme}, "Icons": {"Theme": icons},
               "KDE": {"widgetStyle": "Breeze", "contrast": "3", "frameContrast": "0.2"}})
write("kdeglobals", groups)
write("plasmarc", {"Theme": {"name": "MacSequoia-" + suffix}})
write("kcminputrc", {"Mouse": {"cursorTheme": icons, "cursorSize": "24"}})
write("kwinrc", {"Plugins": {"blurEnabled": "true", "contrastEnabled": "true"},
                 "Effect-blur": {"BlurStrength": "11", "NoiseStrength": "2"}})

os.makedirs(config + "/xkb/symbols", exist_ok=True)
with open(config + "/xkb/symbols/demo", "w", encoding="utf-8") as f:
    f.write(keymap.symbols())
write("kxkbrc", {"Layout": {"Use": "true", "LayoutList": "demo"}})

# The save dialog is a window of its own and larger than the clip: a KWin window
# rule gives it a size that fits the history clip, under the panel, as a user
# could drag it. Below 632 wide its buttons are cut off.
write("kwinrulesrc", {
    "General": {"count": "1", "rules": "1"},
    "1": {"Description": "demo dialogs", "wmclass": "plasmashell", "wmclassmatch": "2", "types": "33",
          "size": "632,430", "sizerule": "2", "position": "452,70", "positionrule": "2"},
})
