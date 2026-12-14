#!/usr/bin/env python3
"""Build the Full SHIFT probe (2026-12-14): classic DSK and Plus CPR.

Question: how far does an R3 HSYNC width of 6, 5 or 4 characters move the
picture on a real monitor, and does a Plus sprite move with the bitmap?
French ACCC v1.11 §14.4 pp.134-135: the monitor centres the line on the Gate
Array's C-HSYNC, so each character less of R3 moves the picture 0.5 us (eight
Mode 2 dots) right; the 5/6 step is less exact than 4/5 and differs by CRTC.
Full models 6 -> 0, 5 -> 8, 4 -> 16 dots (rtl/full_video_transport.v).

Mode 2, standard 64 us frame, one C-VSYNC per frame; the interrupt routine
writes R3 at each of the six Gate Array interrupts.
  P1/4 BANDS : R3=6 to line ~35, 5 to ~87, 4 to ~139, 6 below. A vernier
               pair straddles each width change.
  P2/4..P4/4 : the whole frame at R3=6, 5 and 4, for a fixed-camera
               comparison of the same ruler.
Every ruler row: 1-dot posts every 64 dots, a 2-dot centre bar at dots
320-321, minor ticks every 8 dots on raster 6, and (Plus) a 1-dot bar at dot
SPRITE_BAR that a red 16x16 sprite abuts on its right in each band.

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
import classic_b25  # noqa: E402

STEM = 'full-shift-20261214'
PAGE_COUNT = 4
LINE_BYTES = 80
POST_PITCH = 64
CENTRE_BAR = 320            # dots 320-321
SPRITE_BAR = 472            # 1-dot bitmap bar; the sprite starts one dot right
SPRITE_X_ORIGIN = 0         # sprite X of bitmap dot 0 (checked by the replay)
SPRITE_YS = (8, 56, 104, 160)   # one 16-line sprite inside each P1 band
VERNIER_BASE = 256
VERNIER_TICKS = 17          # k = 0..16
VERNIER_INDEX = 8           # model coincidence index on every boundary

# R3 per Gate Array interrupt after the frame VSYNC: interrupt k=0 lands two
# lines into VSYNC (line 242), then 294, 34, 86, 138, 190. High nibble: an
# 8-line VSYNC on CRTC0 and CRTC3 (CRTC1 ignores it).
WIDTHS = {
    0: (6, 6, 5, 4, 6, 6),
    1: (6,) * 6,
    2: (5,) * 6,
    3: (4,) * 6,
}
# Rightward displacement Full applies to each width (dots).
FULL_DISPLACEMENT = {6: 0, 5: 8, 4: 16}

# P1 row layout: rows 0 and 24 are text. (upper row, lower row, upper
# width, lower width) per vernier pair; the width change lies between them.
VERNIERS = ((3, 6, 6, 5), (9, 12, 5, 4), (16, 19, 4, 6))
BAND_LABELS = ((2, 'R3=6'), (7, 'R3=5'), (13, 'R3=4'), (21, 'R3=6'))

BLANK, RULER, VERNIER_UP = 0, 1, 2


def vernier_offset(upper, lower):
    """Lower-scale origin that puts the model coincidence at VERNIER_INDEX.
    Upper tick k sits at BASE+8k+U, lower tick k at BASE+9k+c+L; they meet
    at k = U-L-c."""
    return FULL_DISPLACEMENT[upper] - FULL_DISPLACEMENT[lower] - VERNIER_INDEX


def lower_offsets():
    return sorted({vernier_offset(u, l) for _, _, u, l in VERNIERS})


def dot(line, x):
    line[x // 8] |= 0x80 >> (x % 8)


def ruler(plus):
    rasters = []
    for r in range(8):
        line = [0] * LINE_BYTES
        dot(line, CENTRE_BAR)
        dot(line, CENTRE_BAR + 1)
        if r < 7:
            for x in range(0, 640, POST_PITCH):
                dot(line, x)
            dot(line, 639)
            if plus:
                dot(line, SPRITE_BAR)
        if r == 6:
            for x in range(0, 640, 8):
                dot(line, x)
        rasters.append(line)
    return rasters


def vernier(pitch, origin, index_rasters):
    rasters = []
    for r in range(8):
        line = [0] * LINE_BYTES
        for k in range(VERNIER_TICKS):
            if r not in index_rasters or k % 4 == 0:
                dot(line, VERNIER_BASE + origin + pitch * k)
        rasters.append(line)
    return rasters


def patterns(plus):
    out = [[[0] * LINE_BYTES] * 8, ruler(plus), vernier(8, 0, (0, 1))]
    out += [vernier(9, c, (6, 7)) for c in lower_offsets()]
    return out


def row_map(page):
    rows = [RULER] * 25
    rows[0] = rows[24] = BLANK
    if page == 0:
        for upper, lower, u, l in VERNIERS:
            rows[upper] = VERNIER_UP
            rows[lower] = 3 + lower_offsets().index(vernier_offset(u, l))
    return rows


def text_entries(entries):
    out = []
    for row, col, string in entries:
        s = string.upper()
        assert col + len(s) <= LINE_BYTES, string
        out.append(f'    db 0 : dw 0x{0xC000 + row * LINE_BYTES + col:04X} : db "{s}",0')
    return out


def page_text(page, plus):
    machine = 'PLUS: RED SPRITE ABUTS BAR' if plus else 'NOTE MACHINE AND CRTC TYPE'
    if page == 0:
        title = 'P1/4 BANDS R3=6/5/4/6'
        rows = [(r, 1, label) for r, label in BAND_LABELS]
    else:
        title = f'P{page + 1}/4 WHOLE FRAME R3={WIDTHS[page][0]}'
        rows = []
    return text_entries([(0, 1, f'FULL SHIFT 2026-12-14 {title}'),
                         (24, 1, f'ANY KEY: NEXT PAGE. {machine}'), *rows])


def hex_lines(data):
    return ['    db ' + ','.join(f'0x{b:02X}' for b in data[k:k + 40]) for k in range(0, len(data), 40)]


def generate(start, plus):
    lines = [f'START_PAGE equ {start}', f'PAGE_COUNT equ {PAGE_COUNT}',
             'page_text_table: dw ' + ', '.join(f'page_{p}_text' for p in range(PAGE_COUNT))]
    for page in range(PAGE_COUNT):
        lines += [f'page_{page}_text:', *page_text(page, plus), '    db 0xFF']
    lines += ['r3_tables:']
    for page in range(PAGE_COUNT):
        lines.append('    db ' + ','.join(f'0x{0x80 | w:02X}' for w in WIDTHS[page]))
    lines += ['row_maps:']
    for page in range(PAGE_COUNT):
        lines.append('    db ' + ','.join(str(p) for p in row_map(page)))
    lines += ['patterns:']
    for pattern in patterns(plus):
        for raster in pattern:
            lines += hex_lines(raster)
    lines += ['crtc_table: db 0,63, 1,40, 2,46, 3,0x86, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF']
    if plus:
        x = SPRITE_BAR + 1 + SPRITE_X_ORIGIN
        lines += ['sprite_attrs:']
        for y in SPRITE_YS:
            lines.append(f'    db 0x{x & 255:02X},0x{x >> 8:02X},{y},0,0x05')   # x1 zoom both ways
        lines += ['unlock_seq: db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE']
    lines += ['font:', *font()]
    return '\n'.join(lines) + '\n'


def assemble(out_dir, stem, start, plus):
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / 'full_shift.inc').write_text(generate(start, plus))
    sjasm = shutil.which('sjasmplus') or '/opt/homebrew/bin/sjasmplus'
    raw = out_dir / f'{stem}.bin'
    subprocess.run([sjasm, '--nologo', '--msg=war', f'-DCLASSIC={0 if plus else 1}', f'--inc={out_dir}',
                    f'--raw={raw}', f'--lst={out_dir / (stem + ".lst")}', f'--sym={out_dir / (stem + ".sym")}',
                    str(HERE / 'full_shift_probe.asm')], check=True)
    return raw.read_bytes()


def build_plus(out_dir: Path, start: int = 0) -> Path:
    out_dir = out_dir.resolve()
    stem = f'{STEM}-plus' + ('' if start == 0 else f'-start{start:02d}')
    code = assemble(out_dir, stem, start, True)
    assert len(code) <= 0x3000, f'program too large: {len(code)} bytes'
    bank = code.ljust(0x4000, b'\0')
    payload = b'AMS!cb00' + struct.pack('<I', len(bank)) + bank
    data = b'RIFF' + struct.pack('<I', len(payload)) + payload
    cpr = out_dir / f'{stem}.cpr'
    cpr.write_bytes(data)
    print(f'{cpr}: {len(code)} bytes, sha256={hashlib.sha256(data).hexdigest()}', flush=True)
    return cpr


def build_classic(out_dir: Path, start: int = 0):
    """Returns (DSK path, program bytes loaded at &1000)."""
    out_dir = out_dir.resolve()
    stem = f'{STEM}-classic' + ('' if start == 0 else f'-start{start:02d}')
    code = assemble(out_dir, stem, start, False)
    image = classic_b25.disk(code, name=b'FSHIFT  BIN', label=b'FULL SHIFT')
    dsk = out_dir / f'{stem}.dsk'
    dsk.write_bytes(image)
    print(f'{dsk}: {len(code)} bytes, sha256={hashlib.sha256(image).hexdigest()}', flush=True)
    return dsk, code


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--out', type=Path, default=HERE.parents[1] / 'output_files/full-shift-probe')
    args = ap.parse_args()
    build_classic(args.out)
    build_plus(args.out)
