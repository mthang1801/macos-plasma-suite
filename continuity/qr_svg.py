"""Pure-Python ISO/IEC 18004 QR Code encoder (Byte mode, Versions 1-10, SVG + Terminal)."""

from __future__ import annotations

import html
from typing import Sequence

_GF_EXP = [0] * 512
_GF_LOG = [0] * 256


def _init_gf() -> None:
    x = 1
    for i in range(255):
        _GF_EXP[i] = x
        _GF_LOG[x] = i
        x <<= 1
        if x & 0x100:
            x ^= 0x11D
    for i in range(255, 512):
        _GF_EXP[i] = _GF_EXP[i - 255]


_init_gf()


def _gf_mul(a: int, b: int) -> int:
    if a == 0 or b == 0:
        return 0
    return _GF_EXP[_GF_LOG[a] + _GF_LOG[b]]


def _rs_generator_poly(nsym: int) -> list[int]:
    g = [1]
    for i in range(nsym):
        next_poly = [0] * (len(g) + 1)
        factor = _GF_EXP[i]
        for idx, coeff in enumerate(g):
            next_poly[idx] ^= coeff
            next_poly[idx + 1] ^= _gf_mul(coeff, factor)
        g = next_poly
    return g


def _rs_encode(data: Sequence[int], nsym: int) -> list[int]:
    gen = _rs_generator_poly(nsym)
    res = list(data) + [0] * nsym
    for i in range(len(data)):
        coef = res[i]
        if coef != 0:
            for j in range(1, len(gen)):
                res[i + j] ^= _gf_mul(gen[j], coef)
    return res[len(data) :]


_ALIGN_POS: dict[int, list[int]] = {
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

_REMAINDER_BITS: dict[int, int] = {
    1: 0,
    2: 7,
    3: 7,
    4: 7,
    5: 7,
    6: 7,
    7: 0,
    8: 0,
    9: 0,
    10: 0,
}

# (version, ec_level) -> (ec_cw_per_block, [(block_count, data_cw), ...])
_EC_TABLE: dict[tuple[int, str], tuple[int, list[tuple[int, int]]]] = {
    (1, "L"): (7, [(1, 19)]),
    (1, "M"): (10, [(1, 16)]),
    (2, "L"): (10, [(1, 34)]),
    (2, "M"): (16, [(1, 28)]),
    (3, "L"): (15, [(1, 55)]),
    (3, "M"): (26, [(1, 44)]),
    (4, "L"): (20, [(1, 80)]),
    (4, "M"): (18, [(2, 32)]),
    (5, "L"): (26, [(1, 108)]),
    (5, "M"): (24, [(2, 43)]),
    (6, "L"): (18, [(2, 68)]),
    (6, "M"): (16, [(4, 27)]),
    (7, "L"): (20, [(2, 78)]),
    (7, "M"): (18, [(4, 31)]),
    (8, "L"): (24, [(2, 97)]),
    (8, "M"): (22, [(2, 38), (2, 39)]),
    (9, "L"): (30, [(2, 116)]),
    (9, "M"): (22, [(3, 36), (2, 37)]),
    (10, "L"): (18, [(2, 68), (2, 69)]),
    (10, "M"): (26, [(4, 43), (1, 44)]),
}

_EC_INDICATOR = {"L": 0b01, "M": 0b00, "Q": 0b11, "H": 0b10}


def _select_version_and_ec(payload_len: int, preferred_ec: str) -> tuple[int, str]:
    order = [preferred_ec] + (["L"] if preferred_ec != "L" else [])
    for ec in order:
        for version in range(1, 11):
            _, groups = _EC_TABLE[(version, ec)]
            total_data_cw = sum(cnt * dc for cnt, dc in groups)
            cc_bits = 8 if version <= 9 else 16
            header_bits = 4 + cc_bits
            capacity_bytes = (total_data_cw * 8 - header_bits) // 8
            if payload_len <= capacity_bytes:
                return version, ec
    raise ValueError(f"QR payload too long ({payload_len} bytes; max supported 271 bytes)")


def _encode_codewords(payload: bytes, version: int, ec_level: str) -> list[int]:
    ec_cw, groups = _EC_TABLE[(version, ec_level)]
    total_data_cw = sum(cnt * dc for cnt, dc in groups)

    bits: list[int] = []

    def push_bits(val: int, width: int) -> None:
        for shift in range(width - 1, -1, -1):
            bits.append((val >> shift) & 1)

    push_bits(0b0100, 4)  # Byte mode
    push_bits(len(payload), 8 if version <= 9 else 16)
    for b in payload:
        push_bits(b, 8)

    max_bits = total_data_cw * 8
    terminator = min(4, max_bits - len(bits))
    push_bits(0, terminator)
    while len(bits) % 8 != 0:
        bits.append(0)

    data_cw: list[int] = []
    for i in range(0, len(bits), 8):
        byte_val = 0
        for j in range(8):
            byte_val = (byte_val << 1) | bits[i + j]
        data_cw.append(byte_val)

    pad_bytes = (0xEC, 0x11)
    pad_idx = 0
    while len(data_cw) < total_data_cw:
        data_cw.append(pad_bytes[pad_idx % 2])
        pad_idx += 1

    data_blocks: list[list[int]] = []
    ec_blocks: list[list[int]] = []
    offset = 0
    for count, dc in groups:
        for _ in range(count):
            blk = data_cw[offset : offset + dc]
            offset += dc
            data_blocks.append(blk)
            ec_blocks.append(_rs_encode(blk, ec_cw))

    out: list[int] = []
    max_data_len = max(len(b) for b in data_blocks)
    for i in range(max_data_len):
        for blk in data_blocks:
            if i < len(blk):
                out.append(blk[i])
    for i in range(ec_cw):
        for eblk in ec_blocks:
            out.append(eblk[i])
    return out


def _place_function_patterns(version: int) -> tuple[list[list[bool]], list[list[bool]]]:
    n = 21 + 4 * (version - 1)
    grid = [[False] * n for _ in range(n)]
    reserved = [[False] * n for _ in range(n)]

    def set_fn(r: int, c: int, val: bool) -> None:
        grid[r][c] = val
        reserved[r][c] = True

    def place_finder(top: int, left: int) -> None:
        for r in range(-1, 8):
            for c in range(-1, 8):
                rr, cc = top + r, left + c
                if 0 <= rr < n and 0 <= cc < n:
                    if 0 <= r <= 6 and 0 <= c <= 6:
                        dark = (
                            r in (0, 6)
                            or c in (0, 6)
                            or (2 <= r <= 4 and 2 <= c <= 4)
                        )
                    else:
                        dark = False
                    set_fn(rr, cc, dark)

    place_finder(0, 0)
    place_finder(0, n - 7)
    place_finder(n - 7, 0)

    for i in range(8, n - 8):
        dark = (i % 2) == 0
        set_fn(6, i, dark)
        set_fn(i, 6, dark)

    # Dark module (4 * version + 9, 8)
    set_fn(4 * version + 9, 8, True)

    centers = _ALIGN_POS.get(version, [])
    for ar in centers:
        for ac in centers:
            if reserved[ar][ac]:
                continue
            for dr in range(-2, 3):
                for dc in range(-2, 3):
                    dark = max(abs(dr), abs(dc)) != 1
                    set_fn(ar + dr, ac + dc, dark)

    # Format info placeholders (will be filled per mask)
    for c in range(9):
        if c != 6:
            reserved[8][c] = True
    for r in range(9):
        if r != 6:
            reserved[r][8] = True
    for r in range(n - 7, n):
        reserved[r][8] = True
    for c in range(n - 8, n):
        reserved[8][c] = True

    # Version info for v >= 7
    if version >= 7:
        vinfo = _bch_version_bits(version)
        for i in range(18):
            bit = bool((vinfo >> i) & 1)
            r = i // 3
            c = n - 11 + (i % 3)
            set_fn(r, c, bit)
            set_fn(c, r, bit)

    return grid, reserved


def _bch_format_bits(ec_level: str, mask_id: int) -> int:
    data = (_EC_INDICATOR[ec_level] << 3) | mask_id
    d = data << 10
    gen = 0b10100110111
    for shift in range(14, 9, -1):
        if d & (1 << shift):
            d ^= gen << (shift - 10)
    return ((data << 10) | d) ^ 0x5412


def _bch_version_bits(version: int) -> int:
    d = version << 12
    gen = 0b1111100100101
    for shift in range(17, 11, -1):
        if d & (1 << shift):
            d ^= gen << (shift - 12)
    return (version << 12) | d


def _mask_bit(mask_id: int, r: int, c: int) -> bool:
    if mask_id == 0:
        return (r + c) % 2 == 0
    if mask_id == 1:
        return r % 2 == 0
    if mask_id == 2:
        return c % 3 == 0
    if mask_id == 3:
        return (r + c) % 3 == 0
    if mask_id == 4:
        return ((r // 2) + (c // 3)) % 2 == 0
    if mask_id == 5:
        return ((r * c) % 2 + (r * c) % 3) == 0
    if mask_id == 6:
        return (((r * c) % 2) + ((r * c) % 3)) % 2 == 0
    return (((r + c) % 2) + ((r * c) % 3)) % 2 == 0


def _apply_format_bits(grid: list[list[bool]], ec_level: str, mask_id: int) -> None:
    n = len(grid)
    bits = _bch_format_bits(ec_level, mask_id)

    coords1 = (
        [(8, c) for c in range(0, 6)]
        + [(8, 7), (8, 8), (7, 8)]
        + [(r, 8) for r in range(5, -1, -1)]
    )
    for idx, (r, c) in enumerate(coords1):
        grid[r][c] = bool((bits >> (14 - idx)) & 1)

    coords2 = (
        [(r, 8) for r in range(n - 1, n - 8, -1)]
        + [(8, c) for c in range(n - 8, n)]
    )
    for idx, (r, c) in enumerate(coords2):
        grid[r][c] = bool((bits >> (14 - idx)) & 1)


def _penalty_score(grid: list[list[bool]]) -> int:
    n = len(grid)
    score = 0

    # N1: 5+ same color modules in row/col
    for line in grid:
        run = 1
        for i in range(1, n):
            if line[i] == line[i - 1]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)
    for c in range(n):
        run = 1
        for r in range(1, n):
            if grid[r][c] == grid[r - 1][c]:
                run += 1
            else:
                if run >= 5:
                    score += 3 + (run - 5)
                run = 1
        if run >= 5:
            score += 3 + (run - 5)

    # N2: 2x2 same color blocks
    for r in range(n - 1):
        for c in range(n - 1):
            v = grid[r][c]
            if v == grid[r][c + 1] == grid[r + 1][c] == grid[r + 1][c + 1]:
                score += 3

    # N3: finder-like 1:1:3:1:1 with 4 light modules
    pat_a = (True, False, True, True, True, False, True, False, False, False, False)
    pat_b = (False, False, False, False, True, False, True, True, True, False, True)
    for r in range(n):
        row = grid[r]
        for c in range(n - 10):
            seg = tuple(row[c : c + 11])
            if seg == pat_a or seg == pat_b:
                score += 40
    for c in range(n):
        for r in range(n - 10):
            seg = tuple(grid[r + k][c] for k in range(11))
            if seg == pat_a or seg == pat_b:
                score += 40

    # N4: dark ratio deviation from 50%
    dark_count = sum(1 for row in grid for cell in row if cell)
    pct = (dark_count * 100) // (n * n)
    prev_m = abs((pct // 5) * 5 - 50) // 5
    next_m = abs(((pct + 4) // 5) * 5 - 50) // 5
    score += min(prev_m, next_m) * 10
    return score


def encode_qr_matrix(text: str, ec_level: str = "M") -> list[list[bool]]:
    """Encode UTF-8 text into a boolean QR matrix (True = dark module)."""
    payload = text.encode("utf-8")
    pref_ec = ec_level if ec_level in ("L", "M") else "M"
    version, resolved_ec = _select_version_and_ec(len(payload), pref_ec)
    codewords = _encode_codewords(payload, version, resolved_ec)

    bitstream: list[int] = []
    for cw in codewords:
        for shift in range(7, -1, -1):
            bitstream.append((cw >> shift) & 1)
    bitstream.extend([0] * _REMAINDER_BITS.get(version, 0))

    base_grid, reserved = _place_function_patterns(version)
    n = len(base_grid)

    best_grid: list[list[bool]] | None = None
    best_penalty = 1 << 30

    for mask_id in range(8):
        cand = [row[:] for row in base_grid]
        bit_idx = 0
        col = n - 1
        upward = True
        while col > 0:
            if col == 6:
                col -= 1
            rows = range(n - 1, -1, -1) if upward else range(n)
            for r in rows:
                for c in (col, col - 1):
                    if not reserved[r][c]:
                        bit = bitstream[bit_idx] if bit_idx < len(bitstream) else 0
                        bit_idx += 1
                        if _mask_bit(mask_id, r, c):
                            bit ^= 1
                        cand[r][c] = bool(bit)
            col -= 2
            upward = not upward
        _apply_format_bits(cand, resolved_ec, mask_id)
        pen = _penalty_score(cand)
        if pen < best_penalty:
            best_penalty = pen
            best_grid = cand

    assert best_grid is not None
    return best_grid


def render_svg(
    text: str,
    *,
    module_px: int = 7,
    border: int = 3,
    dark_color: str = "#0B0F17",
    light_color: str = "#FFFFFF",
) -> str:
    """Render QR code as crisp standalone SVG XML."""
    mat = encode_qr_matrix(text)
    n = len(mat)
    total = (n + border * 2) * module_px

    parts = []
    for r in range(n):
        row = mat[r]
        y = (r + border) * module_px
        c = 0
        while c < n:
            if row[c]:
                start = c
                while c < n and row[c]:
                    c += 1
                x = (start + border) * module_px
                w = (c - start) * module_px
                parts.append(f"M{x},{y}h{w}v{module_px}h-{w}z")
            else:
                c += 1

    path_d = "".join(parts)
    title_escaped = html.escape(text, quote=True)
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {total} {total}" '
        f'width="{total}" height="{total}" shape-rendering="crispEdges" '
        f'role="img" aria-label="QR Code for {title_escaped}">'
        f'<rect width="100%" height="100%" rx="12" fill="{light_color}"/>'
        f'<path d="{path_d}" fill="{dark_color}"/>'
        f"</svg>"
    )


def render_terminal_utf8(text: str, *, border: int = 2) -> str:
    """Render compact half-block Unicode QR code suitable for terminal display."""
    mat = encode_qr_matrix(text)
    n = len(mat)
    full_w = n + border * 2
    padded = [[False] * full_w for _ in range(border)]
    for row in mat:
        padded.append([False] * border + row + [False] * border)
    padded.extend([[False] * full_w for _ in range(border)])
    if len(padded) % 2 == 1:
        padded.append([False] * full_w)

    # Render black modules on bright white paper background via half blocks
    # False (light module) fills white space; True (dark module) renders black block.
    lines: list[str] = []
    white_bg = "\033[47;30m"
    reset = "\033[0m"
    for r in range(0, len(padded), 2):
        top_row = padded[r]
        bot_row = padded[r + 1]
        chars = []
        for c in range(full_w):
            t = top_row[c]
            b = bot_row[c]
            if t and b:
                chars.append("█")
            elif t and not b:
                chars.append("▀")
            elif not t and b:
                chars.append("▄")
            else:
                chars.append(" ")
        lines.append(white_bg + "".join(chars) + reset)
    return "\n".join(lines)

