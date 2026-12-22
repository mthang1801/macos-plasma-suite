#!/usr/bin/env bash
# Generate synthetic media probe samples (no real user data).
set -euo pipefail
umask 077

if [[ $# != 1 || -z $1 ]]; then
    echo "usage: $0 DEST" >&2
    exit 2
fi

dest=$1
mkdir -p -- "$dest"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/island-samples.XXXXXXXX")
trap 'rm -r -- "$tmp"' EXIT

# PNG showing "CAM 47".
if command -v magick >/dev/null 2>&1; then
    magick -size 640x240 xc:white -fill black -gravity center -pointsize 120 -annotate 0 'CAM 47' -strip "PNG:$tmp/sample.png"
else
    python3 - "$tmp/sample.png" <<'PY'
import struct, sys, zlib

FONT = {
    "C": ["01110", "10001", "10000", "10000", "10000", "10001", "01110"],
    "A": ["01110", "10001", "10001", "11111", "10001", "10001", "10001"],
    "M": ["10001", "11011", "10101", "10101", "10001", "10001", "10001"],
    " ": ["00000", "00000", "00000", "00000", "00000", "00000", "00000"],
    "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
    "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
}
text = "CAM 47"
scale = 14
pad_x, pad_y = 40, 40
glyph_w, glyph_h, gap = 5, 7, 1
w = pad_x * 2 + (len(text) * (glyph_w + gap) - gap) * scale
h = pad_y * 2 + glyph_h * scale
rows = [bytearray([255] * w) for _ in range(h)]
for i, ch in enumerate(text):
    gx = pad_x + i * (glyph_w + gap) * scale
    for r, bits in enumerate(FONT[ch]):
        for c, bit in enumerate(bits):
            if bit == "1":
                for sy in range(scale):
                    row = rows[pad_y + r * scale + sy]
                    x0 = gx + c * scale
                    row[x0:x0 + scale] = b"\x00" * scale

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)

raw = b"".join(b"\x00" + bytes(r) for r in rows)
ihdr = struct.pack(">IIBBBBB", w, h, 8, 0, 0, 0, 0)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
with open(sys.argv[1], "wb") as f:
    f.write(png)
PY
fi

# Minimal hand-written valid PDF 1.4 containing "LAM 82".
python3 - "$tmp/sample.pdf" <<'PY'
import sys

stream = b"BT\n/F1 48 Tf\n72 720 Td\n(LAM 82) Tj\nET\n"
objects = [
    b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
    b"2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n",
    b"3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>\nendobj\n",
    b"4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
    f"5 0 obj\n<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"endstream\nendobj\n",
]
buf = bytearray(b"%PDF-1.4\n")
offsets = [0]
for obj in objects:
    offsets.append(len(buf))
    buf.extend(obj)
xref_pos = len(buf)
buf.extend(f"xref\n0 {len(offsets)}\n".encode("ascii"))
buf.extend(b"0000000000 65535 f \n")
for off in offsets[1:]:
    buf.extend(f"{off:010d} 00000 n \n".encode("ascii"))
buf.extend(
    f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode("ascii")
)
with open(sys.argv[1], "wb") as f:
    f.write(buf)
PY

# WAV (16 kHz mono s16 PCM) speaking "lemon thirty six".
espeak-ng -v en -w "$tmp/raw.wav" "lemon thirty six"
if command -v ffmpeg >/dev/null 2>&1; then
    ffmpeg -nostdin -loglevel error -y -i "$tmp/raw.wav" -ar 16000 -ac 1 -sample_fmt s16 -f wav "$tmp/sample.wav"
else
    python3 - "$tmp/raw.wav" "$tmp/sample.wav" <<'PY'
import struct, sys, wave

with wave.open(sys.argv[1], "rb") as src:
    ch = src.getnchannels()
    sw = src.getsampwidth()
    sr = src.getframerate()
    n = src.getnframes()
    raw = src.readframes(n)

def decode(data, width):
    out = []
    if width == 1:
        for b in data:
            out.append((b - 128) / 128.0)
    elif width == 2:
        for (v,) in struct.iter_unpack("<h", data):
            out.append(v / 32768.0)
    elif width == 4:
        for (v,) in struct.iter_unpack("<i", data):
            out.append(v / 2147483648.0)
    else:
        raise ValueError(f"unsupported sample width: {width}")
    return out

samples = decode(raw, sw)
mono = [sum(samples[i:i + ch]) / ch for i in range(0, len(samples), ch)]
target_sr = 16000
out_len = max(1, int(round(len(mono) * target_sr / sr)))
resampled = bytearray()
for i in range(out_len):
    pos = i * (sr / target_sr)
    lo = int(pos)
    hi = min(lo + 1, len(mono) - 1)
    frac = pos - lo
    val = mono[lo] * (1.0 - frac) + mono[hi] * frac
    iv = max(-32768, min(32767, int(round(val * 32767.0))))
    resampled.extend(struct.pack("<h", iv))

with wave.open(sys.argv[2], "wb") as dst:
    dst.setnchannels(1)
    dst.setsampwidth(2)
    dst.setframerate(target_sr)
    dst.writeframes(bytes(resampled))
PY
fi

# Verify file types, headers, audio format and size limits.
python3 - "$tmp" <<'PY'
import os, struct, sys, wave

d = sys.argv[1]

png_path = os.path.join(d, "sample.png")
png = open(png_path, "rb").read()
assert 0 < len(png) <= 5 << 20, f"bad png size: {len(png)}"
assert png[:8] == b"\x89PNG\r\n\x1a\n" and png[12:16] == b"IHDR", "invalid png header"
w, h = struct.unpack(">II", png[16:24])
assert w > 0 and h > 0 and w * h <= 8_000_000, f"bad png dimensions: {w}x{h}"

pdf_path = os.path.join(d, "sample.pdf")
pdf = open(pdf_path, "rb").read()
assert 0 < len(pdf) <= 10 << 20, f"bad pdf size: {len(pdf)}"
assert pdf.startswith(b"%PDF-") and pdf.rstrip().endswith(b"%%EOF"), "invalid pdf framing"

wav_path = os.path.join(d, "sample.wav")
assert 0 < os.path.getsize(wav_path) <= 10 << 20, "bad wav size"
with wave.open(wav_path, "rb") as wv:
    assert wv.getframerate() == 16000, f"bad wav rate: {wv.getframerate()}"
    assert wv.getnchannels() == 1, f"bad wav channels: {wv.getnchannels()}"
    assert wv.getsampwidth() == 2, f"bad wav width: {wv.getsampwidth()}"
    assert wv.getnframes() > 0, "empty wav"
PY

if command -v pdftotext >/dev/null 2>&1; then
    pdftotext "$tmp/sample.pdf" - | grep -q 'LAM 82'
fi

if command -v file >/dev/null 2>&1; then
    [[ $(file -b --mime-type "$tmp/sample.png") == image/png ]]
    [[ $(file -b --mime-type "$tmp/sample.pdf") == application/pdf ]]
    wav_mime=$(file -b --mime-type "$tmp/sample.wav")
    [[ $wav_mime == audio/wav || $wav_mime == audio/x-wav ]]
fi

chmod 0644 "$tmp/sample.png" "$tmp/sample.pdf" "$tmp/sample.wav"
mv -f -- "$tmp/sample.png" "$tmp/sample.pdf" "$tmp/sample.wav" "$dest/"
