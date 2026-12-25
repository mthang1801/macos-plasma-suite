"""Pointer, keyboard and eyes of a scene, inside the private session.

The pointer and keys go through KWin's fake input; where things are comes from
the GEO lines of Probe.qml and KWin's window log; frames come from recorder.py.
"""
import atexit
import json
import math
import os
import re
import socket
import struct
import subprocess
import sys
import time

import keymap

BENCH = os.environ["BENCH_DIR"]
HERE = os.path.dirname(os.path.abspath(__file__))
KEYS = keymap.table()


class Input:
    def __init__(self):
        self.s = socket.socket(socket.AF_UNIX)
        self.s.connect(os.environ["XDG_RUNTIME_DIR"] + "/" + os.environ["WAYLAND_DISPLAY"])
        self.msg(1, 1, struct.pack("<I", 2))  # get_registry
        self.msg(1, 0, struct.pack("<I", 3))  # sync
        buf, name, done = b"", None, False
        while not done:
            buf += self.s.recv(65536)
            while len(buf) >= 8:
                obj, op, size = struct.unpack("<IHH", buf[:8])
                if len(buf) < size:
                    break
                body, buf = buf[8:size], buf[size:]
                if obj == 2 and op == 0:
                    number, length = struct.unpack("<II", body[:8])
                    if body[8:8 + length - 1] == b"org_kde_kwin_fake_input":
                        name, version = number, struct.unpack("<I", body[-4:])[0]
                if obj == 3:
                    done = True
        if name is None:
            sys.exit("KWin offers no fake input")
        self.msg(2, 0, struct.pack("<I", name) + self.string("org_kde_kwin_fake_input")
                 + struct.pack("<II", min(version, 4), 4))
        self.msg(4, 0, self.string("demo") + self.string("demo"))
        self.at = (0.0, 0.0)
        time.sleep(.3)

    def msg(self, obj, op, body=b""):
        self.s.sendall(struct.pack("<IHH", obj, op, 8 + len(body)) + body)

    def string(self, text):
        data = text.encode() + b"\0"
        return struct.pack("<I", len(data)) + data + b"\0" * (-len(data) % 4)

    def fixed(self, value):
        return struct.pack("<i", int(value * 256))

    def warp(self, x, y):
        self.at = (x, y)
        self.msg(4, 9, self.fixed(x) + self.fixed(y))

    def button(self, down):
        self.msg(4, 2, struct.pack("<II", 0x110, down))

    def keycode(self, code, down):
        self.msg(4, 10, struct.pack("<II", code, down))

    def wheel(self, amount):
        self.msg(4, 3, struct.pack("<I", 0) + self.fixed(amount))


class Stage:
    def __init__(self):
        self.input = Input()
        self.recorder = None
        self.window = None

    # ---- where things are ----
    def windows(self):
        with open(BENCH + "/windows.log", errors="replace") as f:
            return [dict(re.findall(r"(\w+)=(\S+)", line)) for line in f if "layer=" in line]

    def island(self):
        """x, y, w, h of the Island's open window."""
        found = [w for w in self.windows()
                 if w["layer"] in "3456789" and 300 < float(w["w"]) < 1400 and float(w["h"]) > 200]
        return [float(found[-1][k]) for k in "xywh"]

    def dialog(self, wait=10):
        """x, y, w, h of the file dialog, once KWin has placed it."""
        end = time.time() + wait
        while True:
            found = [w for w in self.windows() if w["layer"] == "2" and 300 < float(w["w"]) < 1000]
            if found and found[-1]["event"] != "removed":
                return [float(found[-1][k]) for k in "xywh"]
            if time.time() > end:
                raise SystemExit("no dialog: %s" % self.windows()[-6:])
            time.sleep(.1)

    def items(self):
        with open(BENCH + "/shell.log", errors="replace") as f:
            lines = [line for line in f if "GEO [" in line]
        return json.loads(lines[-1][lines[-1].index("GEO [") + 4:]) if lines else []

    def find(self, name, index=0, label=None, wait=8):
        """(x, y, w, h) on the screen of a named item of the tab."""
        end = time.time() + wait
        while True:
            found = [i for i in self.items() if i[0] == name and (label is None or label in i[5]) and i[3] > 0]
            if len(found) > (index if index >= 0 else -index - 1):
                _, x, y, w, h, _ = found[index]
                ox, oy = self.island()[:2]
                return ox + x, oy + y, w, h
            if time.time() > end:
                raise SystemExit("not on screen: %s %s %s; seen %s" % (
                    name, index, label, sorted({i[0] for i in self.items()})))
            time.sleep(.1)

    def centre(self, name, index=0, label=None, dx=0.5, dy=0.5):
        x, y, w, h = self.find(name, index, label)
        return x + w * dx, y + h * dy

    # ---- the pointer ----
    def move(self, x, y, seconds=None):
        x0, y0 = self.input.at
        if seconds is None:
            seconds = 0.28 + math.hypot(x - x0, y - y0) / 1100
        begun = time.monotonic()
        while True:
            t = min(1, (time.monotonic() - begun) / seconds)
            e = 4 * t ** 3 if t < .5 else 1 - (-2 * t + 2) ** 3 / 2
            self.input.warp(x0 + (x - x0) * e, y0 + (y - y0) * e)
            if t >= 1:
                return
            time.sleep(1 / 90)

    def press(self, rest=0.3):
        time.sleep(rest)
        self.input.button(1)
        time.sleep(.1)
        self.input.button(0)

    def click(self, name, index=0, label=None, after=0.3, dx=0.5, dy=0.5):
        self.move(*self.centre(name, index, label, dx, dy))
        self.press()
        time.sleep(after)

    def choose(self, label, after=0.3):
        """A click on a row of a menu, found by its words."""
        end = time.time() + 8
        while True:
            found = [i for i in self.items() if label in i[5] and i[3] > 0]
            if found:
                break
            if time.time() > end:
                raise SystemExit("no menu row " + label)
            time.sleep(.1)
        _, x, y, w, h, _ = found[-1]
        ox, oy = self.island()[:2]
        self.move(ox + x + min(w, 90) / 2, oy + y + h / 2)
        self.press()
        time.sleep(after)

    def hover(self, x, y, rest=0.4):
        self.move(x, y)
        time.sleep(rest)

    def scroll(self, ticks, gap=0.07):
        for _ in range(abs(ticks)):
            self.input.wheel(15 if ticks > 0 else -15)
            time.sleep(gap)

    def drag(self, x0, y0, x1, y1):
        self.move(x0, y0)
        self.input.button(1)
        time.sleep(.2)
        self.move(x1, y1, 1.0)
        self.input.button(0)
        time.sleep(.8)

    # ---- the keyboard ----
    def tap(self, code, shift=False, altgr=False, hold=0.012):
        held = [keymap.SPECIAL[n] for n, on in (("Shift", shift), ("AltGr", altgr)) if on]
        for modifier in held:
            self.input.keycode(modifier, 1)
        self.input.keycode(code, 1)
        time.sleep(hold)
        self.input.keycode(code, 0)
        for modifier in held:
            self.input.keycode(modifier, 0)

    def key(self, name):
        code = keymap.SPECIAL.get(name) or KEYS[name][0]
        self.tap(code, hold=0.05)
        time.sleep(.04)

    def chord(self, modifier, letter):
        self.input.keycode(keymap.SPECIAL[modifier], 1)
        time.sleep(.04)
        self.key(letter)
        self.input.keycode(keymap.SPECIAL[modifier], 0)
        time.sleep(.04)

    def type(self, text, speed=24):
        for n, char in enumerate(text):
            if char in keymap.SPECIAL:
                self.tap(keymap.SPECIAL[char])
            else:
                self.tap(*KEYS[char])
            gap = 1 / speed * (1.6 if char == " " else 0.8 + (n * 7 % 5) / 10)
            time.sleep(max(0, gap - .012))

    # ---- frames ----
    def record(self, name, rect, fps=25):
        out = "%s/frames/%s" % (BENCH, name)
        os.makedirs(out, exist_ok=True)
        self.recorder = (out, subprocess.Popen(
            [sys.executable, HERE + "/recorder.py", out, *[str(int(v)) for v in rect], str(fps)]))
        atexit.register(self.stop)  # a scene that gives up ends its recorder too
        time.sleep(.5)

    def stop(self):
        if not getattr(self, "recorder", None):
            return
        out, process = self.recorder
        open(out + "/stop", "w").close()
        process.wait(timeout=20)
        self.recorder = None

    def snap(self, name, rect):
        """One picture of the rectangle, as a PNG."""
        from PIL import Image
        import recorder
        data, w, h, stride = recorder.Screen().grab(*[int(v) for v in rect])
        os.makedirs(BENCH + "/shots", exist_ok=True)
        Image.frombuffer("RGB", (w, h), data, "raw", "BGRX", stride, 1).save(
            "%s/shots/%s.png" % (BENCH, name), optimize=True)

    def said(self, request, wait=15):
        """Waits until the stand-in was asked this."""
        end = time.time() + wait
        while time.time() < end:
            with open(BENCH + "/service.log", errors="replace") as f:
                if "REQ " + request in f.read():
                    return
            time.sleep(.1)
        raise SystemExit("never asked: " + request)

    def shown(self, label, wait=15):
        """Waits until some named item carries this text."""
        end = time.time() + wait
        while time.time() < end:
            if any(label in i[5] for i in self.items()):
                return
            time.sleep(.1)
        raise SystemExit("never shown: " + label)

    def has(self, name, label=None):
        return any(i[0] == name and i[3] > 0 and (label is None or label in i[5]) for i in self.items())

    def until(self, check, what, wait=20):
        end = time.time() + wait
        while not check():
            if time.time() > end:
                raise SystemExit("never shown: " + what)
            time.sleep(.1)

    def answered(self):
        """Waits for the answer to start and then to end (the stop button)."""
        self.until(lambda: self.has("aiStopGlyph"), "a running answer")
        self.until(lambda: not self.has("aiStopGlyph"), "the end of the answer", 40)

    def together(self, *commands):
        for process in [subprocess.Popen(c, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for c in commands]:
            process.wait(timeout=30)

    def run(self, *command):
        self.together(command)
