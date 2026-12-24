#!/usr/bin/env python3
"""Records what the Dock's Python helpers answer, for the agent's tests.

Builds a home with `.desktop` files in a temporary directory, runs the helpers
on it and stores their answers in `dock_golden/`. `@` stands for the temporary
directory. `tree.json` is the home itself, so that the agent's tests can build
the same one. Usage:

    dock_golden.py --write    store the answers
    dock_golden.py --check    compare them with the helpers of today
"""

import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
STORE = HERE / "dock_golden"
CODE = HERE.parents[1] / "plasmoids/dock/contents/code"

LOCAL = "home/.local/share/applications"
FLATPAK = "home/.local/share/flatpak/exports/share/applications"
SYSTEM = "usr/share/applications"
OTHER = "opt/share/applications"


def app(name, *lines, exec_="run", kind="Application"):
    text = ["[Desktop Entry]", f"Type={kind}", f"Name={name}", *lines]
    if exec_ is not None:
        text.append(f"Exec={exec_}")
    return "\n".join(text) + "\n"


def files():
    """Path -> content (latin-1, so that bytes which are no UTF-8 survive)."""
    out = {
        # The local file hides the one of the system.
        f"{LOCAL}/hidden-by-user.desktop": app("Hidden", "Hidden=true"),
        f"{SYSTEM}/hidden-by-user.desktop": app("Visible"),
        f"{LOCAL}/override.desktop": app("My override", "Icon=mine"),
        f"{SYSTEM}/override.desktop": app("System version"),
        # A local file without Exec does not hide it.
        f"{LOCAL}/broken-override.desktop": app("Broken", exec_=None),
        f"{SYSTEM}/broken-override.desktop": app("Whole"),
        # An empty local file does not either.
        f"{LOCAL}/empty-override.desktop": "",
        f"{SYSTEM}/empty-override.desktop": app("Not empty"),
        f"{SYSTEM}/link.desktop": app("A link", kind="Link"),
        f"{SYSTEM}/nodisplay.desktop": app("No display", "NoDisplay= TRUE "),
        f"{SYSTEM}/display.desktop": app("Display", "NoDisplay=false"),
        f"{SYSTEM}/only-gnome.desktop": app("Only GNOME", "OnlyShowIn=GNOME;Unity;"),
        f"{SYSTEM}/only-kde.desktop": app("Only KDE", "OnlyShowIn=GNOME; kde ;"),
        f"{SYSTEM}/not-kde.desktop": app("Not KDE", "NotShowIn=KDE;"),
        f"{SYSTEM}/not-gnome.desktop": app("Not GNOME", "NotShowIn=GNOME;"),
        f"{SYSTEM}/try-path.desktop": app("Try path", "TryExec=present"),
        f"{SYSTEM}/try-path-missing.desktop": app("Try path missing", "TryExec=absent"),
        f"{SYSTEM}/try-path-plain.desktop": app("Try no program", "TryExec=plain"),
        f"{SYSTEM}/try-absolute.desktop": app("Try absolute", "TryExec=@/bin/present"),
        f"{SYSTEM}/try-absolute-missing.desktop": app("Try absolute missing",
                                                      "TryExec=@/bin/absent"),
        f"{SYSTEM}/localized.desktop": app(
            "Files", "Name[vi]=Tệp", "Name[vi_VN]=Tệp tin", "GenericName=Manager",
            "GenericName[vi]=Quản lý", "Comment=Browse", "Comment[vi]=", "Keywords=a;b c;",
            "Keywords[vi_VN]=thư mục;Ổ đĩa;"),
        f"{SYSTEM}/kde/deep/nested.desktop": app("Nested"),
        f"{SYSTEM}/groups.desktop": "# first\n\n[Other]\nName=Wrong\n" + app(
            "Groups", "Icon = spaced ", "no equals sign", "=no key")
        + "[Desktop Action new]\nName=Action\nExec=action\n[Desktop Entry]\nName=Late\n",
        f"{SYSTEM}/twice.desktop": app("First", "Name=Second"),
        f"{SYSTEM}/not-utf8.desktop": app("Caf\u00e9 X").encode("latin-1").decode("latin-1"),
        f"{SYSTEM}/crlf.desktop": app("Windows lines").replace("\n", "\r\n"),
        f"{SYSTEM}/no-name.desktop": "[Desktop Entry]\nType=Application\nExec=run\n",
        f"{SYSTEM}/notes.txt": app("No desktop file"),
        f"{SYSTEM}/zebra.desktop": app("zebra"),
        f"{SYSTEM}/Alpha.desktop": app("alpha"),
        f"{SYSTEM}/same-b.desktop": app("Same"),
        f"{SYSTEM}/same-A.desktop": app("same"),
        f"{SYSTEM}/dien.desktop": app("Điện"),
        f"{FLATPAK}/org.flat.App.desktop": app("Flat"),
        f"{OTHER}/other.desktop": app("Other", exec_='"a b" %U --x=%%'),
        f"{SYSTEM}/org.kde.dolphin.desktop": app("Dolphin", "Categories=System;FileManager;"),
        f"{LOCAL}/org.kde.kcalc.desktop": app("KCalc", "Categories=Utility;"),
    }
    for category in ("Development", "Translation", "Graphics", "Game", "Network", "Chat",
                     "Office", "Science", "Settings", "TerminalEmulator", "Utility",
                     "FileManager", "Unknown", "Office;Game;Utility", " Network ; Qt"):
        slug = "".join(c for c in category if c.isalpha()).lower()
        out[f"{SYSTEM}/cat-{slug}.desktop"] = app(f"Cat {slug}", f"Categories={category};")
    return out


LINKS = {
    f"{SYSTEM}/linked": "../../../elsewhere",
    f"{SYSTEM}/dangling.desktop": "nowhere",
}


def tree():
    content = {}
    for path, text in files().items():
        latin = path.endswith("not-utf8.desktop")
        content[path] = {"latin1": latin, "text": text}
    content["elsewhere/found.desktop"] = {"latin1": False, "text": app("Found by a link")}
    return {"files": content, "links": LINKS,
            "programs": ["bin/present"], "plain": ["bin/plain"],
            "directories": ["home/Downloads", "home/.local/share/Trash/files",
                            "home/.local/share/Trash/files/a folder"],
            "trash": ["home/.local/share/Trash/files/one",
                      "home/.local/share/Trash/files/.two"]}


def build(root):
    plan = tree()
    for path in plan["directories"]:
        (root / path).mkdir(parents=True, exist_ok=True)
    for path, item in plan["files"].items():
        target = root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        text = item["text"].replace("@", str(root))
        target.write_bytes(text.encode("latin-1" if item["latin1"] else "utf-8"))
    for path, to in plan["links"].items():
        (root / path).symlink_to(to)
    for path in plan["programs"] + plan["plain"] + plan["trash"]:
        target = root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("#!/bin/sh\n")
        target.chmod(0o755 if path in plan["programs"] else 0o644)


def environment(root, lang):
    env = {"HOME": f"{root}/home", "PATH": f"{root}/bin",
           "XDG_DATA_DIRS": f"{root}/usr/share: {root}/opt/share :"}
    return env | ({"LANG": lang} if lang else {})


CASES = {
    "apps-none": ("apps_scanner.py", ["list", "--refresh"], None),
    "apps-c": ("apps_scanner.py", ["list", "--refresh"], "C"),
    "apps-en": ("apps_scanner.py", ["list", "--refresh"], "en_US.UTF-8"),
    "apps-vi": ("apps_scanner.py", ["list", "--refresh"], "vi_VN.UTF-8"),
    "status": ("trash_helper.py", [], None),
}


def answers():
    with tempfile.TemporaryDirectory(prefix="mga-dock-") as directory:
        root = Path(directory).resolve()
        build(root)
        for name, (script, arguments, lang) in CASES.items():
            run = subprocess.run([sys.executable, "-B", str(CODE / script), *arguments],
                                 env=environment(root, lang), capture_output=True, text=True,
                                 encoding="utf-8", timeout=30, check=True)
            answer = json.loads(run.stdout.replace(str(root), "@"))
            if "apps" in answer:
                # The machine's own Flatpak and Snap apps are listed as well.
                answer["apps"] = [a for a in answer["apps"] if a["desktopPath"].startswith("@")]
            yield name, answer


def dump(value):
    return json.dumps(value, indent=1, ensure_ascii=False, sort_keys=True) + "\n"


def main():
    if sys.argv[1:] not in (["--write"], ["--check"]):
        sys.exit(__doc__)
    wanted = {"tree": tree(), **dict(answers())}
    stale = []
    for name, value in wanted.items():
        path = STORE / f"{name}.json"
        if sys.argv[1] == "--write":
            path.write_text(dump(value), encoding="utf-8")
        elif not path.exists() or path.read_text(encoding="utf-8") != dump(value):
            stale.append(name)
    if stale:
        sys.exit(f"not current: {', '.join(stale)}")
    print(f"{len(wanted)} answers")


if __name__ == "__main__":
    main()
