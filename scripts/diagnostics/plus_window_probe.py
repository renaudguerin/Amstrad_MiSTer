#!/usr/bin/env python3
"""Build the 4-page CPC 6128 Plus window-edge probe CPR (2026-12-09).

Every page keeps one 64 us line and one C-VSYNC per frame, so the RetroTINK
stays locked. Rows 0..9 (lines 0..79) are R1=40 text; from line 80 the
interrupt timing photographed with plus-openitems-20261208 sets R1=64 (> R0),
so display enable stays on through HSYNC and across C0=0. With C0 never
reaching R1 the row start address is not latched again: every 8-line row of
the band region repeats the same 8 raster lines (bytes 800..927 of each
raster bank). Every answer is a white mark one dot wide on black, repeated
on every row, read as present or absent; no reading needs a dot-exact
capture.

Pages:
  P1/4 : HSYNC blank edges. R2=49, R3=15: HSYNC covers C0=49..63 and ends
         on C0=0. One line per raster tests one dot at each edge: does the
         40489 release RGB on the last dot of the hidden character C0=63,
         and does its blank start on the last dot of the shown character
         C0=48?
  P2/4..P4/4 : Full VBLANK onset phase. A 1-line VSYNC (R3h=1, no C-VSYNC)
         at C0=0 of line 112 starts the vertical blank mid-frame, as in
         plus-openitems P1. Every raster carries one test dot, C0=62 dot 15,
         C0=63 dot 0 or C0=63 dot 1, between two references: a bar at
         C0=56..58 and a dot at C0=60 that always reach the first black
         line, and a dot at C0=1 that never does.

Requires /opt/homebrew/bin/sjasmplus (or sjasmplus on PATH).
"""
import argparse
import hashlib
import shutil
import struct
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
from plus_hw_probes import font  # noqa: E402

STEM = 'plus-window-20261209'
PAGE_COUNT = 4
TITLE = 'PLUS WINDOW EDGES 2026-12-09'
FOOTER = 'ANY KEY OR FIRE: NEXT PAGE'
LINE_BYTES = 128          # R1=64: 64 characters, two Mode 2 bytes each
TEXT_BYTES = 80           # R1=40 text rows 0..9
BAND_OFFSET = 800         # band region reads bytes 800..927 of each raster bank

# --------------------------------------------------------------------------
# Character and dot addressing. Character c occupies bytes 2c and 2c+1 of a
# 128-byte line; its dot d (0 = leftmost) is bit 7-(d%8) of byte 2c+d//8.


def dot(line, char, d):
    line[2 * char + d // 8] |= 0x80 >> (d % 8)


# --------------------------------------------------------------------------
# P1: HSYNC blank edges. R2=49, R3=15 (HSYNC C0=49..63, ends on C0=0).
P1_R2 = 49
P1_R3 = 0x8F               # band region only; R3=0x8E above line 80 and below line 202
P1_S1_LINE = 202           # state 1 after the band region (R6=25: 200 lines)
P1_REFERENCE_CHAR = 20     # unblanked copy of chars 62, 63, 0, 1 at 20..23
P1_RIGHT_REFERENCE_CHAR = 30  # unblanked copy of chars 47, 48, 49, 50 at 30..33
# One displayed line per raster, top to bottom: (left-edge marks,
# right-edge marks); marks are (char, dot). Raster 6 is the ruler, raster 7
# stays empty. A monitor line runs from HSYNC end (C0=0) to the next HSYNC,
# so the hidden C0=63 dots at its left edge are fetched by the PREVIOUS
# raster: p1_lines() stores each line's C0>=48 left marks one raster earlier,
# and every displayed line carries its own test marks and reference copies.
P1_RASTERS = [
    ([(63, 15)], [(48, 15)]),
    ([(63, 14)], [(48, 14)]),
    ([(63, 13)], [(48, 13)]),
    ([(0, 0)], [(49, 0)]),
    ([(0, 1)], [(49, 1)]),
    ([(63, d) for d in range(16)], [(49, d) for d in range(16)]),
]
P1_POSTS = (8, 12, 16, 36, 40, 44)   # dot 0 grid posts, never near an edge


def p1_line(own, earlier, right):
    """Raster line: posts, its own references, left marks fetched on this
    raster (own, C0<48), left marks shown on the next displayed line
    (earlier, C0>=48), and its right-edge marks."""
    line = [0] * LINE_BYTES
    for c in P1_POSTS:
        dot(line, c, 0)
    for char, d in earlier:
        dot(line, char, d)
    for char, d in own:
        if char < 48:
            dot(line, char, d)
        # Reference copy: char 62 -> 20, 63 -> 21, 0 -> 22, 1 -> 23.
        dot(line, P1_REFERENCE_CHAR + (char - 62) % 64, d)
    for char, d in right:
        dot(line, char, d)
        dot(line, P1_RIGHT_REFERENCE_CHAR + (char - 47), d)
    return line


def p1_ruler():
    line = [0] * LINE_BYTES
    for c in range(0, 49):
        dot(line, c, 0)
    for b in range(2 * 2, 2 * 6):
        line[b] = 0xAA            # chars 2..5: alternate dots, the capture's dot pitch
    return line


def p1_lines():
    lefts = [left for left, _ in P1_RASTERS] + [[], []]       # rasters 6, 7: no left marks
    hidden = [[m for m in lefts[(r + 1) % 8] if m[0] >= 48] for r in range(8)]
    lines = [p1_line(left, hidden[r], right) for r, (left, right) in enumerate(P1_RASTERS)]
    ruler, empty = p1_ruler(), [0] * LINE_BYTES
    for line, r in ((ruler, 6), (empty, 7)):
        for char, d in hidden[r]:
            dot(line, char, d)
    return lines + [ruler, empty]


# --------------------------------------------------------------------------
# P2-P4: Full VBLANK onset phase. R2=42, R3=0x1E (VSYNC 1 line) at R7=14.
P2_R2 = 42
P2_ONSET_ROW = 14                 # 1-line VSYNC at C0=0 of line 112
P2_BAR = range(56, 59)            # always reaches the first black line
P2_CONTROL_SEEN = (60, 0)         # far left of any onset: always kept
P2_CONTROL_BLANK = (1, 0)         # far right of any onset: always blanked
# Test dots, one per page, one dot apart across the 2-dot pixel the
# 2026-12-08 photo left open (IMG_4435: the first black line keeps 16 dots
# before the C0=0 pixel).
P2_MARKS = ((62, 15), (63, 0), (63, 1))


def p2_line(mark):
    line = [0] * LINE_BYTES
    for c in P2_BAR:
        line[2 * c] = line[2 * c + 1] = 0xFF
    dot(line, *P2_CONTROL_SEEN)
    dot(line, *P2_CONTROL_BLANK)
    dot(line, *mark)
    return line


# --------------------------------------------------------------------------
def text_entries(entries):
    """(row, byte column, string) on an 80-byte text row; asm lines for print_block."""
    out = []
    for row, col, string in entries:
        s = string.upper().replace('"', "'")
        assert col + len(s) <= TEXT_BYTES, string
        out.append(f'    db 0 : dw 0x{0xC000 + row * TEXT_BYTES + col:04X} : db "{s}",0')
    return out


def p1_text():
    return text_entries([
        (0, 2, f'{TITLE}  P1/4  HSYNC BLANK EDGES'),
        (1, 2, 'R2=49 R3=15: HSYNC C0=49-63, ENDS ON C0=0. BELOW LINE 80 R1=64:'),
        (2, 2, 'DISPLAY ENABLE STAYS ON THROUGH HSYNC. EACH 8-LINE ROW BELOW, TOP'),
        (3, 2, 'TO BOTTOM, HAS ONE WHITE DOT PER LINE AT EACH EDGE (CHAR.DOT):'),
        (4, 2, 'L1 63.15 + 48.15   L2 63.14 + 48.14   L3 63.13 + 48.13'),
        (5, 2, 'L4  0.0  + 49.0    L5  0.1  + 49.1    L6 ALL 63 + ALL 49'),
        (6, 2, 'L7 RULER: DOT 0 OF C0=0-48.  L8 EMPTY.  COPIES AT C0=20-23, 30-33.'),
        (8, 2, FOOTER),
    ])


def p2_text(page):
    char, d = P2_MARKS[page - 1]
    return text_entries([
        (0, 2, f'{TITLE}  P{page + 1}/4  FULL VBLANK ONSET'),
        (1, 2, 'R2=42. BELOW LINE 80 R1=64. A 1-LINE VSYNC (R3H=1, NO C-VSYNC)'),
        (2, 2, 'AT C0=0 OF LINE 112 STARTS THE VERTICAL BLANK MID-FRAME.'),
        (3, 2, f'TEST DOT THIS PAGE: C0={char} DOT {d}.  REFERENCES: BAR C0=56-58'),
        (4, 2, 'AND DOT C0=60.0 ALWAYS REACH THE FIRST BLACK LINE, DOT C0=1.0'),
        (5, 2, 'NEVER DOES. DOES THE TEST DOT END WITH THE BAR OR WITH C0=1.0?'),
        (8, 2, FOOTER),
    ])


def hex_lines(data):
    return ['    db ' + ','.join(f'0x{b:02X}' for b in data[k:k + 32]) for k in range(0, len(data), 32)]


def generate(start: int, *, cyan=False) -> str:
    lines = [
        f'START_PAGE equ {start}',
        f'PAGE_COUNT equ {PAGE_COUNT}',
        f'BAND_OFFSET equ {BAND_OFFSET}',
        f'P1_R3 equ 0x{P1_R3:02X}',
        f'P1_S1_LINE equ {P1_S1_LINE}',
        f'P2_ONSET_ROW equ {P2_ONSET_ROW}',
        'page_text_table: dw page_0_text, page_1_text, page_2_text, page_3_text',
        'page_0_text:', *p1_text(), '    db 0xFF',
    ]
    for page in range(1, PAGE_COUNT):
        lines += [f'page_{page}_text:', *p2_text(page), '    db 0xFF']
    lines += ['p1_lines:']
    for data in p1_lines():
        lines += hex_lines(data)
    lines += ['p2_lines:']
    for mark in P2_MARKS:
        lines += hex_lines(p2_line(mark))
    lines += [
        'unlock_seq: db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE',
        # pen 0 black, pen 1 white; border black
        f'pal_m2: db 0x00,0x00, {0x0F if cyan else 0xFF},0x0F',
        f'crtc_p1: db 0,63, 1,40, 2,{P1_R2}, 3,0x8E, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF',
        f'crtc_p2: db 0,63, 1,40, 2,{P2_R2}, 3,0x1E, 4,38, 5,0, 6,25, 7,{P2_ONSET_ROW}, 8,0, 9,7, 12,0x30, 13,0, 0xFF',
        'font:', *font(),
    ]
    return '\n'.join(lines) + '\n'


def check_glyphs():
    import pri_alias_probe
    from plus_hw_probes import EXTRA_GLYPHS
    have = set(dict(pri_alias_probe.FONT, **EXTRA_GLYPHS))
    missing = set()
    for entries in (p1_text(), *(p2_text(p) for p in range(1, PAGE_COUNT))):
        for line in entries:
            missing |= {c for c in line.split('"')[1] if c not in have}
    assert not missing, f'missing glyphs: {sorted(missing)}'


def build(out_dir: Path, start: int = 0, *, cyan=False) -> Path:
    check_glyphs()
    out_dir = out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = STEM if start == 0 else f'{STEM}-start{start:02d}'
    (out_dir / 'plus_window.inc').write_text(generate(start, cyan=cyan))
    sjasm = shutil.which('sjasmplus') or '/opt/homebrew/bin/sjasmplus'
    raw = out_dir / f'{stem}.bin'
    subprocess.run([
        sjasm, '--nologo', '--msg=war', f'--inc={out_dir}', f'--raw={raw}',
        f'--lst={out_dir / (stem + ".lst")}', f'--sym={out_dir / (stem + ".sym")}',
        str(HERE / 'plus_window_probe.asm'),
    ], check=True)
    code = raw.read_bytes()
    assert len(code) <= 0x3000, f'program too large: {len(code)} bytes'
    bank = code.ljust(0x4000, b'\0')
    payload = b'AMS!cb00' + struct.pack('<I', len(bank)) + bank
    data = b'RIFF' + struct.pack('<I', len(payload)) + payload
    cpr = out_dir / f'{stem}.cpr'
    cpr.write_bytes(data)
    print(f'{cpr}: {len(code)} bytes, sha256={hashlib.sha256(data).hexdigest()}', flush=True)
    return cpr


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--out', type=Path, default=HERE)
    ap.add_argument('--start', type=int, default=0, choices=range(PAGE_COUNT))
    ap.add_argument('--all-starts', action='store_true')
    args = ap.parse_args()
    for s in (range(PAGE_COUNT) if args.all_starts else [args.start]):
        build(args.out, s)
