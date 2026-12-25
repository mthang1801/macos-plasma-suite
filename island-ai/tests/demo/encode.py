#!/usr/bin/env python3
"""encode.py FRAMES OUT.webp [--quality Q] [--hold S] [--idle S]
encode.py FRAMES --sheet OUT.png [--at S,S,...]

Makes an animated WebP from the frames recorder.py wrote. A frame lasts until
the next one; a picture that stands still longer than --idle is cut to it, the
only change to the time. Nothing is painted over or sped up.
"""
import argparse
import json
import zlib

from PIL import Image


def load(folder):
    frames, end = [], 0
    with open(folder + "/index.jsonl") as f:
        for line in f:
            row = json.loads(line)
            if row["file"] is None:
                end = row["t"]
            else:
                frames.append(row)
    for a, b in zip(frames, frames[1:]):
        a["d"] = b["t"] - a["t"]
    frames[-1]["d"] = max(0.04, end - frames[-1]["t"])
    return frames


def picture(folder, row):
    with open(folder + "/" + row["file"], "rb") as f:
        data = zlib.decompress(f.read())
    return Image.frombuffer("RGB", (row["w"], row["h"]), data, "raw", "BGRX", row["stride"], 1)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("frames")
    p.add_argument("out", nargs="?")
    p.add_argument("--quality", type=int, default=82)
    p.add_argument("--lossless", action="store_true")
    p.add_argument("--hold", type=float, help="how long the last frame stays")
    p.add_argument("--idle", type=float, default=1.8)
    p.add_argument("--sheet")
    p.add_argument("--at")
    a = p.parse_args()
    frames = load(a.frames)
    if a.hold:
        frames[-1]["d"] = a.hold
    for row in frames:
        row["d"] = min(row["d"], a.idle)
    total = sum(r["d"] for r in frames)

    if a.sheet:
        times = [float(t) for t in a.at.split(",")] if a.at else [total * i / 11 for i in range(12)]
        picked = []
        for want in times:
            clock = 0
            for row in frames:
                clock += row["d"]
                if clock >= want:
                    break
            picked.append(picture(a.frames, row))
        w, h = picked[0].size
        cols = min(4, len(picked))
        sheet = Image.new("RGB", ((w + 8) * cols, (h + 8) * ((len(picked) + cols - 1) // cols)), "white")
        for i, im in enumerate(picked):
            sheet.paste(im, ((i % cols) * (w + 8), (i // cols) * (h + 8)))
        sheet.save(a.sheet)
        print("%d frames, %.1f s" % (len(frames), total))
        return

    pictures = [picture(a.frames, r) for r in frames]
    durations = [max(10, round(r["d"] * 1000)) for r in frames]
    pictures[0].save(a.out, "WEBP", save_all=True, append_images=pictures[1:], duration=durations, loop=0,
                     lossless=a.lossless, quality=100 if a.lossless else a.quality, method=4)
    moving = [r["d"] for r in frames if r["d"] < 0.1]
    rate = len(moving) / sum(moving) if moving else 0
    print("%s: %d frames, %.1f s, %.0f frames a second in motion" % (a.out, len(frames), total, rate))


if __name__ == "__main__":
    main()
