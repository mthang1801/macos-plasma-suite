"""A keyboard layout of our own, so that fake input can type Vietnamese.

KWin's fake input presses keys, not characters. The layout "demo" is the US one
with Vietnamese letters behind AltGr and AltGr+Shift; theme.py writes it into the
private home and stage.py looks up which keys to press.
"""

# (xkb name, evdev code, plain, with Shift)
ROWS = [("TLDE", 41, "`", "~")]
ROWS += [("AE%02d" % (i + 1), 2 + i, a, b) for i, (a, b) in enumerate(zip("1234567890-=", "!@#$%^&*()_+"))]
ROWS += [("AD%02d" % (i + 1), 16 + i, a, b) for i, (a, b) in enumerate(zip("qwertyuiop[]", "QWERTYUIOP{}"))]
ROWS += [("AC%02d" % (i + 1), 30 + i, a, b) for i, (a, b) in enumerate(zip("asdfghjkl;'", 'ASDFGHJKL:"'))]
ROWS += [("BKSL", 43, "\\", "|")]
ROWS += [("AB%02d" % (i + 1), 44 + i, a, b) for i, (a, b) in enumerate(zip("zxcvbnm,./", "ZXCVBNM<>?"))]

VIETNAMESE = ("áàảãạăắằẳẵặâấầẩẫậđéèẻẽẹêếềểễệíìỉĩịóòỏõọôốồổỗộơớờởỡợúùủũụưứừửữựýỳỷỹỵ"
              "ĐÁÀÂẤĂÔƠƯÊÝÚÓÍÉỞỨ«»–—…")

SPECIAL = {"\n": 28, " ": 57, "Return": 28, "Escape": 1, "BackSpace": 14, "Tab": 15, "Up": 103, "Down": 108,
           "Control": 29, "Shift": 42, "AltGr": 100}


def table():
    """character -> (evdev code, Shift, AltGr)"""
    keys = {}
    for _, code, plain, shifted in ROWS:
        keys[plain], keys[shifted] = (code, False, False), (code, True, False)
    for n, char in enumerate(VIETNAMESE):
        keys[char] = (ROWS[n // 2][1], n % 2 == 1, True)
    return keys


def symbols():
    out = ['default partial alphanumeric_keys', 'xkb_symbols "basic" {', '    name[Group1] = "Demo";']
    for n, (name, _, plain, shifted) in enumerate(ROWS):
        third = VIETNAMESE[2 * n:2 * n + 1]
        fourth = VIETNAMESE[2 * n + 1:2 * n + 2]
        syms = ["U%04X" % ord(c) if c else "NoSymbol" for c in (plain, shifted, third, fourth)]
        out.append('    key <%s> { type[Group1] = "FOUR_LEVEL", [ %s ] };' % (name, ", ".join(syms)))
    out += ['    include "level3(ralt_switch)"', '};', '']
    return "\n".join(out)
