#!/usr/bin/env python3
"""Frames of one rectangle of the private session, pointer included.

recorder.py OUT X Y W H FPS records until OUT/stop exists. It asks KWin's
ScreenShot2 for raw pixels and keeps only frames that differ from the one
before, each with its time: OUT/index.jsonl and OUT/NNNNN.z (zlib, BGRA).
KWin must run with KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1.
"""
import json
import os
import sys
import time
import zlib

import dbus


class Screen:
    def __init__(self):
        obj = dbus.SessionBus().get_object("org.kde.KWin", "/org/kde/KWin/ScreenShot2")
        self.iface = dbus.Interface(obj, "org.kde.KWin.ScreenShot2")

    def grab(self, x, y, w, h):
        """(pixels, width, height, stride) in device pixels."""
        read, write = os.pipe()
        options = dbus.Dictionary({"include-cursor": True, "native-resolution": True}, signature="sv")
        reply = self.iface.CaptureArea(dbus.Int32(x), dbus.Int32(y), dbus.UInt32(w), dbus.UInt32(h),
                                       options, dbus.types.UnixFd(write))
        os.close(write)
        with os.fdopen(read, "rb") as pipe:
            data = pipe.read()
        width, height, stride = int(reply["width"]), int(reply["height"]), int(reply["stride"])
        if len(data) != stride * height:
            raise OSError("short screenshot")
        return data, width, height, stride


def main():
    out, x, y, w, h, fps = sys.argv[1], *map(int, sys.argv[2:7])
    os.makedirs(out, exist_ok=True)
    screen, last, number, taken = Screen(), None, 0, 0
    step, due, began = 1 / fps, time.monotonic(), time.monotonic()
    with open(out + "/index.jsonl", "w") as index:
        while not os.path.exists(out + "/stop"):
            now = time.monotonic()
            data, width, height, stride = screen.grab(x, y, w, h)
            taken += 1
            if data != last:
                last = data
                name = "%05d.z" % number
                with open(out + "/" + name, "wb") as f:
                    f.write(zlib.compress(data, 1))
                index.write(json.dumps(dict(t=round(now - began, 4), file=name, w=width, h=height,
                                            stride=stride)) + "\n")
                index.flush()
                number += 1
            due = max(due + step, time.monotonic())
            time.sleep(max(0, due - time.monotonic()))
        end = time.monotonic() - began
        index.write(json.dumps(dict(t=round(end, 4), file=None, taken=taken)) + "\n")
    print("recorded", number, "distinct of", taken, "frames in %.1f s: %.1f a second" % (end, taken / end))


if __name__ == "__main__":
    main()
