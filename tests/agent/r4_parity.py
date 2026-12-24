#!/usr/bin/env python3
"""Compares `macosglass-agent vision` with the Python helper of Visual Intelligence.

All pictures are drawn here and nothing of the desktop is read or changed: both run in a temporary
home, with a stub for wl-copy and without a session bus. Usage:

    r4_parity.py AGENT           list every difference; the intended ones do not count
    r4_parity.py AGENT --time    time and peak memory, the median of 5 runs each, instead
"""

import argparse
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile
import urllib.parse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "plasmoids/visualintelligence/contents/code/vi_engine.py"
sys.path.insert(0, str(ROOT / "continuity"))

from qr_svg import encode_qr_matrix  # noqa: E402

SIZES = [(8, 8), (39, 30), (120, 40), (419, 179), (420, 180), (640, 300), (1000, 300), (1280, 800), (2458, 1536)]
GROUNDS = {"light": ("white", "black"), "dark": ("#1e1e1e", "#dddddd"), "middle": ("#7a7a7a", "#f4f4f4")}
CODES = ["https://example.com/a?b=1", "WIFI:S:home;T:WPA;P:a\\;b;;", "http://192.168.1.50:8765/setup?code=482910",
         "tel:+84912345678", "Grüße 🙂", "x" * 150]
RUNS = 5


def page(size, ground, ink):
    image = Image.new("RGB", size, ground)
    pen = ImageDraw.Draw(image)
    height = max(9, min(22, size[1] // 3))
    font = ImageFont.load_default(height)
    for n in range(min(30, size[1] // (height * 2) + 1)):
        text = f"Line {n}: visit https://example.com/p/{n} or mail user{n}@example.com, call +84 912 345 {100 + n}"
        pen.text((height, height // 2 + n * height * 2), text, font=font, fill=ink)
    return image


def with_code(image, text, module, place):
    matrix = encode_qr_matrix(text)
    side = (len(matrix) + 8) * module
    image.paste("white", (place[0], place[1], place[0] + side, place[1] + side))
    for r, row in enumerate(matrix):
        for c, dark in enumerate(row):
            if dark:
                x, y = place[0] + (c + 4) * module, place[1] + (r + 4) * module
                image.paste("black", (x, y, x + module, y + module))
    return image


class Room:
    """A home for one call of one program."""

    def __init__(self, directory):
        self.root = Path(directory)
        self.run = self.root / "run/macos-visual-intelligence"
        self.run.mkdir(parents=True)
        (self.root / "bin").mkdir()
        stub = self.root / "bin/wl-copy"
        stub.write_text('#!/bin/sh\n/usr/bin/cat > "${0%/bin/*}/copied"\n')
        stub.chmod(0o755)
        (self.root / "bin/curl").symlink_to("/usr/bin/curl")
        self.env = {"HOME": str(self.root), "PATH": str(self.root / "bin"), "LANG": "C.UTF-8",
                    "XDG_RUNTIME_DIR": str(self.root / "run"), "XDG_PICTURES_DIR": str(self.root / "pictures"),
                    "DBUS_SESSION_BUS_ADDRESS": "unix:path=/nonexistent", "MACOS_GLASS_SANDBOX": "1"}

    def request(self, fields):
        path = self.run / "request-1.ini"
        path.write_text(f"[General]\nrequest={urllib.parse.quote(json.dumps(fields))}\n")
        return str(path)

    def call(self, *command):
        done = subprocess.run([str(word) for word in command], env=self.env, capture_output=True, timeout=60,
                              check=False)
        try:
            return json.loads(done.stdout)
        except ValueError:
            return {"no JSON": done.stdout[:200].decode("utf-8", "replace"), "exit": done.returncode}


def programs(agent):
    return {"python": ("/usr/bin/python3", "-B", ENGINE), "agent": (agent, "vision")}


def compare(agent, name, words, fields=None):
    """The differences, and which of them are intended."""
    answers, files = {}, {}
    for who, command in programs(agent).items():
        with tempfile.TemporaryDirectory(prefix="r4-parity-") as directory:
            room = Room(directory)
            extra = ("--request-file", room.request(fields)) if fields is not None else ()
            answer = room.call(*command, *words, *extra)
            made = answer.get("cropPath") or answer.get("savedPath")
            if made and str(made).startswith(directory):
                with Image.open(made) as image:
                    files[who] = image.convert("RGB")
            copied = room.root / "copied"
            answer["copied"] = copied.read_bytes().hex() if copied.exists() else None
            text = json.dumps(answer).replace(directory, "ROOM")
            answers[who] = json.loads(re.sub(r"(crop-)\d+|(vi-)\d+-\d+", r"\1\2T", text))
    theirs, ours = answers["python"], answers["agent"]
    # Two that fail alike would prove nothing.
    found = [(False, f"{name}: {who} failed: {str(answer)[:200]}")
             for who, answer in answers.items() if answer.get("ok") is not True]
    for key in sorted(set(theirs) | set(ours)):
        if theirs.get(key) == ours.get(key):
            continue
        more = key == "qrCodes" and all(code in ours.get(key, []) for code in theirs.get(key, []))
        found.append((more, f"{name}: {key}: python {str(theirs.get(key))[:150]} | agent {str(ours.get(key))[:150]}"))
    if set(files) != {"python", "agent"} and files:
        found.append((False, f"{name}: only {list(files)} made a picture"))
    elif files and (files["python"].size != files["agent"].size
                    or ImageChops.difference(files["python"], files["agent"]).getbbox()):
        found.append((False, f"{name}: the pictures differ"))
    return found


def cases(directory):
    for size in SIZES:
        for ground, colors in GROUNDS.items():
            path = directory / f"{size[0]}x{size[1]}-{ground}.png"
            page(size, *colors).save(path)
            yield path.stem, ("analyze", "--image", path), None
            if size[0] in (640, 1280):
                for cut in ("0.1000,0.2000,0.4000,0.3000", "0.3333,0.0000,0.6667,1.0000"):
                    yield f"{path.stem} {cut}", ("analyze", "--image", path, "--crop-norm", cut), None
    for n, text in enumerate(CODES):
        for module, size in ((3, (400, 300)), (8, (1280, 800))):
            for ground, colors in (("light", GROUNDS["light"]), ("dark", GROUNDS["dark"])):
                path = directory / f"code{n}-{module}-{ground}.png"
                with_code(page(size, *colors), text, module, (size[0] // 3, size[1] // 9)).save(path)
                yield path.stem, ("analyze", "--image", path), None
    yield "langs", ("langs",), None
    yield "save", ("save-image", "--image", path), None
    yield "copy a picture", ("copy-image", "--image", path), None
    for text in ("a", "Grüße 🙂\n\"%41\\", "cut \ud83d", "long " * 9999):
        yield f"copy {text[:9]!r}", ("copy-text",), {"text": text}
    for seen in ("", "seen", "é" * 200):
        yield f"ask with {seen[:4]!r}", ("ask",), {"prompt": "What?", "ocrText": seen}


def parity(agent, directory):
    all_cases = list(cases(directory))
    with ThreadPoolExecutor(4) as pool:
        results = list(pool.map(lambda case: compare(agent, *case), all_cases))
    found = [difference for result in results for difference in result]
    for intended, text in found:
        print("intended " if intended else "DIFFERENT", text)
    wrong = sum(not intended for intended, _ in found)
    print(f"{len(all_cases)} comparisons, {wrong} differences, {len(found) - wrong} intended ones (more codes read)")
    return wrong == 0


def timing(agent, directory):
    small, dark, code = (directory / f"{name}.png" for name in ("small", "dark", "code"))
    page((1000, 300), *GROUNDS["light"]).save(small)
    page((2458, 1536), *GROUNDS["dark"]).save(dark)
    with_code(page((2458, 1536), *GROUNDS["light"]), CODES[2], 8, (1800, 900)).save(code)
    works = [("langs", ("langs",), None), ("a small picture", ("analyze", "--image", small), None),
             ("a dark screen", ("analyze", "--image", dark), None),
             ("a screen with a code", ("analyze", "--image", code), None), ("copy a text", ("copy-text",), {"text": "x"})]
    for name, words, fields in works:
        for who, command in programs(agent).items():
            seconds, memory = [], []
            for _ in range(RUNS + 1):
                with tempfile.TemporaryDirectory(prefix="r4-parity-") as room_directory:
                    room = Room(room_directory)
                    extra = ("--request-file", room.request(fields)) if fields is not None else ()
                    report = room.root / "time"
                    # Its own small process: a child starts with the peak memory of its parent.
                    room.call("/usr/bin/time", "-o", report, "-f", "%e %M", *command, *words, *extra)
                    values = report.read_text().split()
                    seconds.append(float(values[0]))
                    memory.append(int(values[1]) / 1024)
            # The first one fills the caches.
            print(f"{name:22} {who:7} {statistics.median(seconds[1:]):6.2f} s {statistics.median(memory[1:]):7.1f} MB")
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("agent")
    parser.add_argument("--time", action="store_true")
    options = parser.parse_args()
    agent = str(Path(options.agent).resolve())
    os.environ.pop("DBUS_SESSION_BUS_ADDRESS", None)
    with tempfile.TemporaryDirectory(prefix="r4-parity-") as directory:
        good = (timing if options.time else parity)(agent, Path(directory))
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main())
