#!/usr/bin/env python3
"""User-space QR code decoder & payload classifier for Visual Intelligence."""

from __future__ import annotations

import math
import re
import shutil
import subprocess
from typing import Any

from PIL import Image, ImageOps

# --- Payload Classifier ---

_URL_RE = re.compile(r"^https?://[^\s]+$", re.I)


def _unescape_wifi_field(val: str) -> str:
    return (
        val.replace("\\\\", "\x00")
        .replace("\\;", ";")
        .replace("\\:", ":")
        .replace("\\,", ",")
        .replace('\\"', '"')
        .replace("\x00", "\\")
    )


def _parse_wifi_payload(raw: str) -> dict[str, Any]:
    body = raw[5:]
    fields: dict[str, str] = {}
    i = 0
    key_buf: list[str] = []
    val_buf: list[str] = []
    in_val = False
    while i < len(body):
        ch = body[i]
        if ch == "\\" and i + 1 < len(body):
            target = val_buf if in_val else key_buf
            target.append(ch)
            target.append(body[i + 1])
            i += 2
            continue
        if not in_val and ch == ":":
            in_val = True
        elif ch == ";":
            k = "".join(key_buf).strip().upper()
            v = _unescape_wifi_field("".join(val_buf))
            if k:
                fields[k] = v
            key_buf = []
            val_buf = []
            in_val = False
        else:
            (val_buf if in_val else key_buf).append(ch)
        i += 1
    return {
        "ssid": fields.get("S", ""),
        "password": fields.get("P", ""),
        "security": fields.get("T", "WPA") or "nopass",
        "hidden": fields.get("H", "").lower() == "true",
    }


def classify_qr_payload(raw_text: str) -> dict[str, Any]:
    raw = str(raw_text or "").strip("\x00\r\n ")
    if _URL_RE.match(raw):
        return {
            "raw": raw,
            "kind": "url",
            "title": raw,
            "actionLabel": "Open Link",
            "meta": {"url": raw},
        }
    if raw.upper().startswith("WIFI:"):
        meta = _parse_wifi_payload(raw)
        ssid = meta.get("ssid") or "Wi-Fi Network"
        return {
            "raw": raw,
            "kind": "wifi",
            "title": f"Wi-Fi: {ssid}",
            "actionLabel": "Copy Password" if meta.get("password") else "Copy SSID",
            "meta": meta,
        }
    if raw.lower().startswith("mailto:"):
        addr = raw[7:].split("?", 1)[0].strip()
        return {
            "raw": raw,
            "kind": "email",
            "title": addr or raw,
            "actionLabel": "Copy Email",
            "meta": {"email": addr or raw},
        }
    if raw.lower().startswith("tel:"):
        num = raw[4:].strip()
        return {
            "raw": raw,
            "kind": "phone",
            "title": num or raw,
            "actionLabel": "Copy Number",
            "meta": {"phone": num or raw},
        }
    if raw.lower().startswith("otpauth://"):
        return {
            "raw": raw,
            "kind": "otp",
            "title": "Authenticator Setup URI",
            "actionLabel": "Copy URI",
            "meta": {},
        }
    return {
        "raw": raw,
        "kind": "text",
        "title": raw,
        "actionLabel": "Copy Text",
        "meta": {},
    }


# --- GF(256) Reed-Solomon Error Correction (primitive polynomial 0x11D) ---

_GF_EXP = [0] * 512
_GF_LOG = [0] * 256
_x = 1
for _i in range(255):
    _GF_EXP[_i] = _x
    _GF_LOG[_x] = _i
    _x <<= 1
    if _x & 0x100:
        _x ^= 0x11D
for _i in range(255, 512):
    _GF_EXP[_i] = _GF_EXP[_i - 255]


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _gf_div(a: int, b: int) -> int:
    if b == 0:
        raise ZeroDivisionError("GF(256) division by zero")
    if a == 0:
        return 0
    return _GF_EXP[(_GF_LOG[a] + 255 - _GF_LOG[b]) % 255]


def _gf_poly_mul(p: list[int], q: list[int]) -> list[int]:
    r = [0] * (len(p) + len(q) - 1)
    for j in range(len(q)):
        for i in range(len(p)):
            r[i + j] ^= _gf_mul(p[i], q[j])
    return r


def _gf_poly_eval(poly: list[int], x: int) -> int:
    y = poly[0]
    for c in poly[1:]:
        y = _gf_mul(y, x) ^ c
    return y


def _rs_correct_block(msg_in: list[int], nsym: int) -> list[int] | None:
    msg = list(msg_in)
    synd = [_gf_poly_eval(msg, _GF_EXP[i]) for i in range(nsym)]
    if max(synd) == 0:
        return msg[: len(msg) - nsym]

    # Berlekamp-Massey storing error locator low-degree-first: Lambda(x) = sum err_loc[k] * x^k
    err_loc = [1]
    old_loc = [1]
    for i in range(nsym):
        delta = synd[i]
        for j in range(1, len(err_loc)):
            delta ^= _gf_mul(err_loc[j], synd[i - j])
        old_loc.insert(0, 0)
        if delta != 0:
            if len(old_loc) > len(err_loc):
                new_loc = [_gf_mul(c, delta) for c in old_loc]
                old_loc = [_gf_mul(c, _gf_div(1, delta)) for c in err_loc]
                err_loc = new_loc
            scaled = [_gf_mul(c, delta) for c in old_loc]
            max_len = max(len(err_loc), len(scaled))
            err_loc += [0] * (max_len - len(err_loc))
            scaled += [0] * (max_len - len(scaled))
            err_loc = [a ^ b for a, b in zip(err_loc, scaled)]

    while len(err_loc) > 1 and err_loc[-1] == 0:
        err_loc.pop()
    errs = len(err_loc) - 1
    if errs * 2 > nsym or errs == 0:
        return None

    # Omega(x) = (S(x) * Lambda(x)) mod x^nsym
    omega = [0] * nsym
    for i in range(nsym):
        for j in range(len(err_loc)):
            if i + j < nsym:
                omega[i + j] ^= _gf_mul(synd[i], err_loc[j])

    n_len = len(msg)
    err_pos: list[int] = []
    for pos in range(n_len):
        p = n_len - 1 - pos
        xk_inv = _GF_EXP[(255 - p) % 255]
        val = 0
        px = 1
        for c in err_loc:
            val ^= _gf_mul(c, px)
            px = _gf_mul(px, xk_inv)
        if val == 0:
            err_pos.append(pos)

    if len(err_pos) != errs:
        return None

    # Forney algorithm (fcr = 0): e_k = X_k * Omega(X_k^-1) / Lambda'(X_k^-1)
    for pos in err_pos:
        p = n_len - 1 - pos
        xk = _GF_EXP[p % 255]
        xk_inv = _GF_EXP[(255 - p) % 255]
        omega_val = 0
        px = 1
        for c in omega:
            omega_val ^= _gf_mul(c, px)
            px = _gf_mul(px, xk_inv)
        denom = 0
        px2 = 1
        xk_inv2 = _gf_mul(xk_inv, xk_inv)
        for idx in range(1, len(err_loc), 2):
            denom ^= _gf_mul(err_loc[idx], px2)
            px2 = _gf_mul(px2, xk_inv2)
        if denom == 0:
            return None
        mag = _gf_div(_gf_mul(xk, omega_val), denom)
        msg[pos] ^= mag

    check = [_gf_poly_eval(msg, _GF_EXP[i]) for i in range(nsym)]
    if max(check) != 0:
        return None
    return msg[: n_len - nsym]


# --- ISO/IEC 18004 Tables (Versions 1-10, EC Levels L/M/Q/H) ---

# Alignment pattern center coordinates for Versions 1..10
_ALIGN_POS = {
    1: [],
    2: [6, 18],
    3: [6, 22],
    4: [6, 26],
    5: [6, 30],
    6: [6, 34],
    7: [6, 22, 38],
    8: [6, 24, 42],
    9: [6, 26, 46],
    10: [6, 28, 50],
}

# EC block table: (version, ec_level) -> (ec_cw_per_block, [(count, data_cw), ...])
# ec_level: "L", "M", "Q", "H"
_EC_TABLE: dict[tuple[int, str], tuple[int, list[tuple[int, int]]]] = {
    (1, "L"): (7, [(1, 19)]),
    (1, "M"): (10, [(1, 16)]),
    (1, "Q"): (13, [(1, 13)]),
    (1, "H"): (17, [(1, 9)]),
    (2, "L"): (10, [(1, 34)]),
    (2, "M"): (16, [(1, 28)]),
    (2, "Q"): (22, [(1, 22)]),
    (2, "H"): (28, [(1, 16)]),
    (3, "L"): (15, [(1, 55)]),
    (3, "M"): (26, [(1, 44)]),
    (3, "Q"): (18, [(2, 17)]),
    (3, "H"): (22, [(2, 13)]),
    (4, "L"): (20, [(1, 80)]),
    (4, "M"): (18, [(2, 32)]),
    (4, "Q"): (26, [(2, 24)]),
    (4, "H"): (16, [(4, 9)]),
    (5, "L"): (26, [(1, 108)]),
    (5, "M"): (24, [(2, 43)]),
    (5, "Q"): (18, [(2, 15), (2, 16)]),
    (5, "H"): (22, [(2, 11), (2, 12)]),
    (6, "L"): (18, [(2, 68)]),
    (6, "M"): (16, [(4, 27)]),
    (6, "Q"): (24, [(4, 19)]),
    (6, "H"): (28, [(4, 15)]),
    (7, "L"): (20, [(2, 78)]),
    (7, "M"): (18, [(4, 31)]),
    (7, "Q"): (18, [(2, 14), (4, 15)]),
    (7, "H"): (26, [(4, 13), (1, 14)]),
    (8, "L"): (24, [(2, 97)]),
    (8, "M"): (22, [(2, 38), (2, 39)]),
    (8, "Q"): (22, [(4, 18), (2, 19)]),
    (8, "H"): (26, [(4, 14), (2, 15)]),
    (9, "L"): (30, [(2, 116)]),
    (9, "M"): (22, [(3, 36), (2, 37)]),
    (9, "Q"): (20, [(4, 16), (4, 17)]),
    (9, "H"): (24, [(4, 12), (4, 13)]),
    (10, "L"): (18, [(2, 68), (2, 69)]),
    (10, "M"): (26, [(4, 43), (1, 44)]),
    (10, "Q"): (24, [(6, 19), (2, 20)]),
    (10, "H"): (28, [(6, 15), (2, 16)]),
}

# Format info valid 15-bit BCH(15,5) codes (masked with 0x5412 vs unmasked)
# Precompute 32 valid 15-bit unmasked codes
def _build_format_codes() -> list[tuple[int, str, int]]:
    ec_map = {1: "L", 0: "M", 3: "Q", 2: "H"}
    out: list[tuple[int, str, int]] = []
    for fmt5 in range(32):
        d = fmt5 << 10
        g = 0x537
        for bit in range(14, 9, -1):
            if d & (1 << bit):
                d ^= g << (bit - 10)
        code = ((fmt5 << 10) | d)
        ec_lvl = ec_map[(fmt5 >> 3) & 3]
        mask_id = fmt5 & 7
        out.append((code, ec_lvl, mask_id))
    return out


_FORMAT_CODES = _build_format_codes()

_ALNUM_CHARS = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:"


def _mask_bit(mask_id: int, r: int, c: int) -> int:
    if mask_id == 0:
        cond = (r + c) % 2 == 0
    elif mask_id == 1:
        cond = r % 2 == 0
    elif mask_id == 2:
        cond = c % 3 == 0
    elif mask_id == 3:
        cond = (r + c) % 3 == 0
    elif mask_id == 4:
        cond = ((r // 2) + (c // 3)) % 2 == 0
    elif mask_id == 5:
        cond = ((r * c) % 2 + (r * c) % 3) == 0
    elif mask_id == 6:
        cond = (((r * c) % 2) + ((r * c) % 3)) % 2 == 0
    else:
        cond = (((r + c) % 2) + ((r * c) % 3)) % 2 == 0
    return 1 if cond else 0


def _otsu_threshold(hist: list[int]) -> int:
    total = float(sum(hist))
    if total <= 0:
        return 128
    sum_total = float(sum(i * hist[i] for i in range(256)))
    w_b = 0.0
    sum_b = 0.0
    max_var = -1.0
    best_t = 128
    for t in range(256):
        c = float(hist[t])
        w_b += c
        if w_b <= 0.0:
            continue
        w_f = total - w_b
        if w_f <= 0.0:
            break
        sum_b += t * c
        m_b = sum_b / w_b
        m_f = (sum_total - sum_b) / w_f
        between = w_b * w_f * (m_b - m_f) * (m_b - m_f)
        if between > max_var:
            max_var = between
            best_t = t
    return best_t


def _find_11311_line(line: bytes) -> list[tuple[float, float]]:
    # Returns [(center_idx, module_size)] for 1:1:3:1:1 dark runs in 1D bytes (0=white, 1=dark)
    n = len(line)
    if n < 7 or 1 not in line or 0 not in line:
        return []
    runs_val: list[int] = []
    runs_len: list[int] = []
    runs_start: list[int] = []
    cur = line[0]
    start = 0
    for idx in range(1, n):
        b = line[idx]
        if b != cur:
            runs_val.append(cur)
            runs_len.append(idx - start)
            runs_start.append(start)
            cur = b
            start = idx
    runs_val.append(cur)
    runs_len.append(n - start)
    runs_start.append(start)

    num_runs = len(runs_len)
    if num_runs < 5:
        return []
    hits: list[tuple[float, float]] = []
    for k in range(num_runs - 4):
        if not runs_val[k]:
            continue
        b1 = float(runs_len[k])
        w1 = float(runs_len[k + 1])
        b2 = float(runs_len[k + 2])
        w2 = float(runs_len[k + 3])
        b3 = float(runs_len[k + 4])
        total = b1 + w1 + b2 + w2 + b3
        unit = total / 7.0
        if unit < 1.0:
            continue
        tol = unit * 0.65
        if (
            abs(b1 - unit) <= tol
            and abs(w1 - unit) <= tol
            and abs(b2 - 3.0 * unit) <= (3.0 * unit * 0.50)
            and abs(w2 - unit) <= tol
            and abs(b3 - unit) <= tol
        ):
            center = float(runs_start[k]) + (b1 + w1 + (b2 * 0.5))
            hits.append((center, unit))
    return hits


def _detect_finders(dark: bytes, w: int, h: int) -> list[tuple[float, float, float, int]]:
    step = 1 if min(h, w) < 260 else (2 if min(h, w) < 700 else 3)
    candidates: list[tuple[float, float, float]] = []

    for y in range(0, h, step):
        row = dark[y * w : (y + 1) * w]
        for cx, unit in _find_11311_line(row):
            ix = int(round(cx))
            if ix < 0 or ix >= w:
                continue
            y0 = max(0, int(round(y - unit * 4.5)))
            y1 = min(h, int(round(y + unit * 4.5)))
            col_slice = dark[y0 * w + ix : y1 * w + ix : w]
            for cy_rel, vunit in _find_11311_line(col_slice):
                cy = y0 + cy_rel
                if abs(cy - y) <= max(2.0, unit * 1.5) and abs(vunit - unit) <= max(1.5, unit * 0.55):
                    candidates.append((cx, cy, (unit + vunit) * 0.5))

    for x in range(0, w, step):
        col = dark[x :: w]
        for cy, unit in _find_11311_line(col):
            iy = int(round(cy))
            if iy < 0 or iy >= h:
                continue
            x0 = max(0, int(round(x - unit * 4.5)))
            x1 = min(w, int(round(x + unit * 4.5)))
            row_slice = dark[iy * w + x0 : iy * w + x1]
            for cx_rel, hunit in _find_11311_line(row_slice):
                cx = x0 + cx_rel
                if abs(cx - x) <= max(2.0, unit * 1.5) and abs(hunit - unit) <= max(1.5, unit * 0.55):
                    candidates.append((cx, cy, (unit + hunit) * 0.5))

    clusters: list[list[float]] = []
    for cx, cy, unit in candidates:
        merged = False
        rad = max(6.0, unit * 3.0)
        for cl in clusters:
            mx = cl[0] / cl[3]
            my = cl[1] / cl[3]
            mu = cl[2] / cl[3]
            if math.hypot(cx - mx, cy - my) <= rad and abs(unit - mu) <= max(2.0, mu * 0.6):
                cl[0] += cx
                cl[1] += cy
                cl[2] += unit
                cl[3] += 1
                merged = True
                break
        if not merged:
            clusters.append([cx, cy, unit, 1])

    out = [(cl[0] / cl[3], cl[1] / cl[3], cl[2] / cl[3], int(cl[3])) for cl in clusters]
    out.sort(key=lambda item: item[3], reverse=True)
    return out[:12]


def _order_three_finders(pts: list[tuple[float, float, float, int]]) -> list[tuple[tuple[float, float], tuple[float, float], tuple[float, float], float]]:
    results: list[tuple[tuple[float, float], tuple[float, float], tuple[float, float], float]] = []
    n = len(pts)
    if n < 3:
        return results
    for i in range(n):
        for j in range(i + 1, n):
            for k in range(j + 1, n):
                tri = [pts[i], pts[j], pts[k]]
                avg_u = (tri[0][2] + tri[1][2] + tri[2][2]) / 3.0
                for a_idx, b_idx, c_idx in ((0, 1, 2), (1, 0, 2), (2, 0, 1)):
                    p = (tri[a_idx][0], tri[a_idx][1])
                    q = (tri[b_idx][0], tri[b_idx][1])
                    r = (tri[c_idx][0], tri[c_idx][1])
                    ux, uy = q[0] - p[0], q[1] - p[1]
                    vx, vy = r[0] - p[0], r[1] - p[1]
                    du = math.hypot(ux, uy)
                    dv = math.hypot(vx, vy)
                    if du < avg_u * 10.0 or dv < avg_u * 10.0:
                        continue
                    ratio = du / dv
                    if ratio < 0.72 or ratio > 1.38:
                        continue
                    cos_t = abs((ux * vx + uy * vy) / (du * dv))
                    if cos_t > 0.32:
                        continue
                    # Orient TR & BL via screen-space cross product (TL -> TR x TL -> BL > 0)
                    cross = ux * vy - uy * vx
                    tr, bl = (q, r) if cross > 0 else (r, q)
                    results.append((p, tr, bl, avg_u))
    return results


def _build_function_mask(version: int) -> list[list[bool]]:
    n = 21 + 4 * (version - 1)
    fn = [[False] * n for _ in range(n)]
    for r in range(9):
        for c in range(9):
            fn[r][c] = True
        for c in range(n - 8, n):
            fn[r][c] = True
    for r in range(n - 8, n):
        for c in range(9):
            fn[r][c] = True
    for i in range(n):
        fn[6][i] = True
        fn[i][6] = True
    centers = _ALIGN_POS.get(version, [])
    for ar in centers:
        for ac in centers:
            if (ar <= 8 and ac <= 8) or (ar <= 8 and ac >= n - 8) or (ar >= n - 8 and ac <= 8):
                continue
            for dr in range(ar - 2, ar + 3):
                for dc in range(ac - 2, ac + 3):
                    fn[dr][dc] = True
    if version >= 7:
        for r in range(6):
            for c in range(n - 11, n - 8):
                fn[r][c] = True
        for r in range(n - 11, n - 8):
            for c in range(6):
                fn[r][c] = True
    return fn


def _decode_format_bits(grid: list[list[int]]) -> tuple[str, int] | None:
    n = len(grid)
    c1 = 0
    coords1 = (
        [(8, c) for c in range(0, 6)]
        + [(8, 7), (8, 8), (7, 8)]
        + [(r, 8) for r in range(5, -1, -1)]
    )
    for r, c in coords1:
        c1 = (c1 << 1) | int(grid[r][c])

    c2 = 0
    coords2 = (
        [(r, 8) for r in range(n - 1, n - 8, -1)]
        + [(8, c) for c in range(n - 8, n)]
    )
    for r, c in coords2:
        c2 = (c2 << 1) | int(grid[r][c])

    best_dist = 99
    best_match: tuple[str, int] | None = None
    for raw_word in (c1, c2):
        unmasked = raw_word ^ 0x5412
        for code, ec_lvl, mask_id in _FORMAT_CODES:
            dist = (unmasked ^ code).bit_count()
            if dist < best_dist:
                best_dist = dist
                best_match = (ec_lvl, mask_id)
    if best_dist <= 3:
        return best_match
    return None


def _parse_qr_bitstream(data_bytes: list[int], version: int) -> str | None:
    bit_str = "".join(f"{b:08b}" for b in data_bytes)
    pos = 0
    total_bits = len(bit_str)
    out_parts: list[str] = []

    while pos + 4 <= total_bits:
        mode = int(bit_str[pos : pos + 4], 2)
        pos += 4
        if mode == 0:  # Terminator
            break
        if mode == 1:  # Numeric
            cc_len = 10 if version <= 9 else 12
            if pos + cc_len > total_bits:
                break
            cnt = int(bit_str[pos : pos + cc_len], 2)
            pos += cc_len
            while cnt >= 3:
                if pos + 10 > total_bits:
                    return None
                val = int(bit_str[pos : pos + 10], 2)
                pos += 10
                out_parts.append(f"{val:03d}")
                cnt -= 3
            if cnt == 2:
                if pos + 7 > total_bits:
                    return None
                val = int(bit_str[pos : pos + 7], 2)
                pos += 7
                out_parts.append(f"{val:02d}")
            elif cnt == 1:
                if pos + 4 > total_bits:
                    return None
                val = int(bit_str[pos : pos + 4], 2)
                pos += 4
                out_parts.append(f"{val:01d}")
        elif mode == 2:  # Alphanumeric
            cc_len = 9 if version <= 9 else 11
            if pos + cc_len > total_bits:
                break
            cnt = int(bit_str[pos : pos + cc_len], 2)
            pos += cc_len
            while cnt >= 2:
                if pos + 11 > total_bits:
                    return None
                val = int(bit_str[pos : pos + 11], 2)
                pos += 11
                out_parts.append(_ALNUM_CHARS[val // 45] + _ALNUM_CHARS[val % 45])
                cnt -= 2
            if cnt == 1:
                if pos + 6 > total_bits:
                    return None
                val = int(bit_str[pos : pos + 6], 2)
                pos += 6
                out_parts.append(_ALNUM_CHARS[val])
        elif mode == 4:  # Byte (UTF-8 / ISO-8859-1)
            cc_len = 8 if version <= 9 else 16
            if pos + cc_len > total_bits:
                break
            cnt = int(bit_str[pos : pos + cc_len], 2)
            pos += cc_len
            if pos + cnt * 8 > total_bits:
                break
            raw_bytes = bytes(int(bit_str[pos + j * 8 : pos + (j + 1) * 8], 2) for j in range(cnt))
            pos += cnt * 8
            out_parts.append(raw_bytes.decode("utf-8", errors="replace"))
        elif mode == 7:  # ECI assignment header
            if pos + 8 > total_bits:
                break
            first_b = int(bit_str[pos : pos + 8], 2)
            pos += 8
            if (first_b & 0x80) == 0:
                pass
            elif (first_b & 0xC0) == 0x80:
                pos += 8
            elif (first_b & 0xE0) == 0xC0:
                pos += 16
        else:
            break

    text = "".join(out_parts).strip("\x00")
    return text if text else None


def _sample_and_decode(dark: bytes, w: int, h: int, tl: tuple[float, float], tr: tuple[float, float], bl: tuple[float, float], avg_u: float) -> str | None:
    span = (math.hypot(tr[0] - tl[0], tr[1] - tl[1]) + math.hypot(bl[0] - tl[0], bl[1] - tl[1])) * 0.5
    est_n = int(round((span / max(1.0, avg_u)) + 7.0))
    est_ver = max(1, min(10, int(round((est_n - 21) / 4.0)) + 1))

    candidate_vers = [est_ver]
    for dv in (-1, 1):
        v2 = est_ver + dv
        if 1 <= v2 <= 10 and v2 not in candidate_vers:
            candidate_vers.append(v2)

    for version in candidate_vers:
        n = 21 + 4 * (version - 1)
        denom = float(n - 7)
        if denom <= 0:
            continue
        ux = (tr[0] - tl[0]) / denom
        uy = (tr[1] - tl[1]) / denom
        vx = (bl[0] - tl[0]) / denom
        vy = (bl[1] - tl[1]) / denom

        br_corr_x = 0.0
        br_corr_y = 0.0
        if version >= 2:
            pred_x = tl[0] + (n - 10.5) * ux + (n - 10.5) * vx
            pred_y = tl[1] + (n - 10.5) * uy + (n - 10.5) * vy
            rad = max(2, int(round(avg_u * 2.5)))
            best_score = -1
            best_pt = (pred_x, pred_y)
            for dy in range(-rad, rad + 1):
                py = int(round(pred_y + dy))
                if py - 2 < 0 or py + 2 >= h:
                    continue
                for dx in range(-rad, rad + 1):
                    px = int(round(pred_x + dx))
                    if px - 2 < 0 or px + 2 >= w:
                        continue
                    if not dark[py * w + px]:
                        continue
                    ring_hits = 0
                    for ox, oy in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                        rx = int(round(px + ox * avg_u))
                        ry = int(round(py + oy * avg_u))
                        if 0 <= ry < h and 0 <= rx < w and not dark[ry * w + rx]:
                            ring_hits += 1
                    for ox, oy in ((-2, 0), (2, 0), (0, -2), (0, 2)):
                        rx = int(round(px + ox * avg_u))
                        ry = int(round(py + oy * avg_u))
                        if 0 <= ry < h and 0 <= rx < w and dark[ry * w + rx]:
                            ring_hits += 1
                    if ring_hits > best_score:
                        best_score = ring_hits
                        best_pt = (float(px), float(py))
            if best_score >= 6:
                br_corr_x = best_pt[0] - pred_x
                br_corr_y = best_pt[1] - pred_y

        grid = [[0] * n for _ in range(n)]
        for r in range(n):
            dr = float(r) - 3.5
            tv = max(0.0, min(1.0, (float(r) - 3.5) / max(1.0, float(n - 10.5))))
            for c in range(n):
                dc = float(c) - 3.5
                tu = max(0.0, min(1.0, (float(c) - 3.5) / max(1.0, float(n - 10.5))))
                px = tl[0] + dc * ux + dr * vx + (tu * tv * br_corr_x)
                py = tl[1] + dc * uy + dr * vy + (tu * tv * br_corr_y)
                ix = int(round(px))
                iy = int(round(py))
                if 0 <= iy < h and 0 <= ix < w:
                    grid[r][c] = 1 if dark[iy * w + ix] else 0

        fmt = _decode_format_bits(grid)
        if fmt is None:
            continue
        ec_lvl, mask_id = fmt
        spec = _EC_TABLE.get((version, ec_lvl))
        if not spec:
            continue
        ec_cw_per_blk, groups = spec

        fn_mask = _build_function_mask(version)
        bits: list[int] = []
        col = n - 1
        upward = True
        while col > 0:
            if col == 6:
                col -= 1
            rows_iter = range(n - 1, -1, -1) if upward else range(n)
            for row in rows_iter:
                for dc in (0, -1):
                    cc = col + dc
                    if not fn_mask[row][cc]:
                        bit = int(grid[row][cc]) ^ _mask_bit(mask_id, row, cc)
                        bits.append(bit)
            upward = not upward
            col -= 2

        total_cw = sum(cnt * (dcw + ec_cw_per_blk) for cnt, dcw in groups)
        if len(bits) < total_cw * 8:
            continue

        codewords = [0] * total_cw
        for idx in range(total_cw):
            bval = 0
            base = idx * 8
            for b in range(8):
                bval = (bval << 1) | bits[base + b]
            codewords[idx] = bval

        blocks: list[list[int]] = []
        for cnt, dcw in groups:
            for _ in range(cnt):
                blocks.append([0] * (dcw + ec_cw_per_blk))

        max_dcw = max(dcw for _, dcw in groups)
        cw_idx = 0
        for d_pos in range(max_dcw):
            blk_idx = 0
            for cnt, dcw in groups:
                for _ in range(cnt):
                    if d_pos < dcw:
                        blocks[blk_idx][d_pos] = codewords[cw_idx]
                        cw_idx += 1
                    blk_idx += 1

        blk_sizes = []
        for cnt, dcw in groups:
            for _ in range(cnt):
                blk_sizes.append(dcw)

        for e_pos in range(ec_cw_per_blk):
            for blk_idx, dcw in enumerate(blk_sizes):
                blocks[blk_idx][dcw + e_pos] = codewords[cw_idx]
                cw_idx += 1

        data_all: list[int] = []
        ok_rs = True
        for blk in blocks:
            corrected = _rs_correct_block(blk, ec_cw_per_blk)
            if corrected is None:
                ok_rs = False
                break
            data_all.extend(corrected)

        if not ok_rs:
            continue
        decoded = _parse_qr_bitstream(data_all, version)
        if decoded:
            return decoded

    return None


def _decode_qr_builtin(pil_img: Image.Image) -> list[str]:
    gray_img = pil_img.convert("L")
    w0, h0 = gray_img.size
    if w0 < 12 or h0 < 12:
        return []
    if min(w0, h0) < 220:
        scale = max(2, int(math.ceil(240.0 / min(w0, h0))))
        gray_img = gray_img.resize((w0 * scale, h0 * scale), Image.Resampling.NEAREST)

    padded_normal = ImageOps.expand(gray_img, border=18, fill=255)
    padded_inv = ImageOps.invert(padded_normal)
    w, h = padded_normal.size

    found: list[str] = []
    seen: set[str] = set()

    for img_pass in (padded_normal, padded_inv):
        thresh = _otsu_threshold(img_pass.histogram())
        for delta in (0, -24, 24):
            t_val = max(15, min(240, thresh + delta))
            lut = [1 if i < t_val else 0 for i in range(256)]
            dark = img_pass.point(lut).tobytes()
            clusters = _detect_finders(dark, w, h)
            if len(clusters) < 3:
                continue
            for tl, tr, bl, avg_u in _order_three_finders(clusters):
                val = _sample_and_decode(dark, w, h, tl, tr, bl, avg_u)
                if val and val not in seen:
                    seen.add(val)
                    found.append(val)
            if found:
                return found
    return found


def decode_qr_image(pil_img: Image.Image, image_path: str | None = None) -> list[dict[str, Any]]:
    raw_hits: list[str] = []
    seen: set[str] = set()

    def add_hit(val: str) -> None:
        clean = str(val or "").strip("\x00\r\n ")
        if clean and clean not in seen:
            seen.add(clean)
            raw_hits.append(clean)

    # 1. System CLI zbarimg if available
    zbar_bin = shutil.which("zbarimg")
    if zbar_bin and image_path:
        try:
            proc = subprocess.run(
                [zbar_bin, "--quiet", "--raw", image_path],
                capture_output=True,
                text=True,
                timeout=3.0,
                check=False,
            )
            if proc.returncode in (0, 4) and proc.stdout.strip():
                for line in proc.stdout.splitlines():
                    add_hit(line)
        except Exception:
            pass

    # 2. Python optional bindings if installed (zxingcpp / pyzbar / cv2)
    if not raw_hits:
        try:
            import zxingcpp  # type: ignore

            for res in zxingcpp.read_barcodes(pil_img):
                if getattr(res, "text", None):
                    add_hit(res.text)
        except Exception:
            pass

    if not raw_hits:
        try:
            from pyzbar import pyzbar  # type: ignore

            for res in pyzbar.decode(pil_img):
                data = getattr(res, "data", b"")
                if data:
                    add_hit(data.decode("utf-8", errors="replace"))
        except Exception:
            pass

    if not raw_hits:
        try:
            import cv2  # type: ignore
            import numpy as _np  # type: ignore

            det = cv2.QRCodeDetector()
            arr = _np.asarray(pil_img.convert("RGB"))
            ok, texts, _, _ = det.detectAndDecodeMulti(arr)
            if ok and texts:
                for t in texts:
                    add_hit(t)
        except Exception:
            pass

    # 3. Zero-dependency built-in ISO/IEC 18004 QR decoder (Versions 1-10)
    if not raw_hits:
        for val in _decode_qr_builtin(pil_img):
            add_hit(val)

    return [classify_qr_payload(raw) for raw in raw_hits]
