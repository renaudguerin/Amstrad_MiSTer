#!/usr/bin/env python3
"""Replay the photographed 2026-12-08 6128+ open-items probe (P1-P6) on production T80."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
import plus_batch_probe as batch_probe  # noqa: E402
import plus_openitems_probe as probe  # noqa: E402
from plus_hw_probes_sim import build_model  # noqa: E402

# HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-08, Open-items Probe
# local/captures/plus-openitems-20261208-hardware/: IMG_4435.HEIC (P1/6 Full VBLANK onset), IMG_4436-IMG_4438.HEIC
# (P2/6-P4/6 mixed-byte 0->1, 1->2, 1->3, 3->1, 2->3, 3->2), IMG_4439.HEIC
# (P5/6 DCSR bit 3), IMG_4440.HEIC (P6/6 DMA loop context, channels 0-2).
# Capture guide and photo reading: local/dev/docs/plus/plus-probe-openitems-2026-12-08.md.

# P1: Full presentation (presentation delay + colour converter, Full profile).
# The 24-pixel mode 1 code at C0=62, 63, 0 (2 dots per pixel); the first
# black line keeps WRKGWGWR (8 pixels, read at 2-dot resolution) and the last
# band line before the line-200 border keeps WRKGWGWR GRWRWGRG (32 dots). The
# black band is 26 lines tall: the first black line plus 25 fully black lines.
# Window-edge P2/4 (2026-12-09, IMG_4442.heic under
# local/captures/plus-window-20261209-hardware/) blanks C0=62 dot 15, so the
# eighth pixel keeps one of its two dots: 15 code dots.
P1_CODE = 'WRKGWGWRGRWRWGRGWKWGKWKR'
P1_ONSET_DOTS = 15
P1_BORDER_DOTS = 32
P1_BLACK_LINES = 25
P1_COLOURS = {'000': '.', 'fff': 'W', 'f00': 'R', '0f0': 'G', '555': 'K', '00a': 'B'}

# P2-P4: displayed RGB at x=330..384 across every split scanline, as in the
# follow-up replay: 6 pre-blank outgoing dots, 32 blank dots, 1 outgoing
# blank-exit dot, 8 mixed-byte dots and 8 settled incoming dots. The mixed
# byte and its neighbours were measured on each photo band by band.
BLANK_DOTS = '.' * 32
SEAM_EXPECTATIONS = {
    (2, 'TOP', 32): (  # 0->1
        (0x80, 'YYY...', '.', 'YYYY....', 'YY......'),
        (0x40, '...YYY', 'Y', '....YY..', '..YY....'),
        (0x20, 'RRR...', '.', '......YY', '....YY..'),
        (0x10, '...RRR', 'R', '........', '......YY'),
        (0x08, 'CCC...', '.', 'CCCC....', 'CC......'),
        (0x04, '...CCC', 'C', '....CC..', '..CC....'),
        (0x02, 'GGG...', '.', '......CC', '....CC..'),
        (0x01, '...GGG', 'G', '........', '......CC'),
    ),
    (2, 'BOT', 168): (  # 1->2
        (0x80, 'Y.....', '.', 'YY......', 'Y.......'),
        (0x40, '.YY...', '.', '..YY....', '.Y......'),
        (0x20, '...YY.', '.', '....Y...', '..Y.....'),
        (0x10, '.....Y', 'Y', '.....Y..', '...Y....'),
        (0x08, 'C.....', '.', '......Y.', '....Y...'),
        (0x04, '.CC...', '.', '.......Y', '.....Y..'),
        (0x02, '...CC.', '.', '........', '......Y.'),
        (0x01, '.....C', 'C', '........', '.......Y'),
    ),
    (3, 'TOP', 32): (  # 1->3
        (0x80, 'Y.....', '.', 'YY......', 'YYYY....'),
        (0x40, '.YY...', '.', '..YY....', '....YYYY'),
        (0x20, '...YY.', '.', '....YYYY', '........'),
        (0x10, '.....Y', 'Y', '........', '........'),
        (0x08, 'C.....', '.', 'CC......', 'CCCC....'),
        (0x04, '.CC...', '.', '..CC....', '....CCCC'),
        (0x02, '...CC.', '.', '....CCCC', '........'),
        (0x01, '.....C', 'C', '........', '........'),
    ),
    (3, 'BOT', 168): (  # 3->1
        (0x80, 'YYY...', '.', 'YYYY....', 'YY......'),
        (0x40, '...YYY', 'Y', '....YY..', '..YY....'),
        (0x20, '......', '.', '......YY', '....YY..'),
        (0x10, '......', '.', '........', '......YY'),
        (0x08, 'CCC...', '.', 'CCCC....', 'CC......'),
        (0x04, '...CCC', 'C', '....CC..', '..CC....'),
        (0x02, '......', '.', '......CC', '....CC..'),
        (0x01, '......', '.', '........', '......CC'),
    ),
    (4, 'TOP', 32): (  # 2->3
        (0x80, '......', '.', 'Y.......', 'YYYY....'),
        (0x40, 'Y.....', '.', '.Y......', '....YYYY'),
        (0x20, '.Y....', '.', '..Y.....', '........'),
        (0x10, '..Y...', '.', '...Y....', '........'),
        (0x08, '...Y..', '.', 'C...YYYY', 'CCCC....'),
        (0x04, '....Y.', '.', '.C......', '....CCCC'),
        (0x02, '.....Y', '.', '..C.....', '........'),
        (0x01, '......', 'Y', '...C....', '........'),
    ),
    (4, 'BOT', 168): (  # 3->2
        (0x80, 'YYY...', '.', 'YYYY....', 'Y.......'),
        (0x40, '...YYY', 'Y', '....Y...', '.Y......'),
        (0x20, '......', '.', '.....Y..', '..Y.....'),
        (0x10, '......', '.', '......Y.', '...Y....'),
        (0x08, 'CCC...', '.', '.......Y', '....Y...'),
        (0x04, '...CCC', 'C', '........', '.....Y..'),
        (0x02, '......', '.', '........', '......Y.'),
        (0x01, '......', '.', '........', '.......Y'),
    ),
}

RGB_MAP = {
    (0, 0, 0): '.',
    (255, 255, 0): 'Y',
    (0, 255, 255): 'C',
    (255, 0, 255): 'M',
    (255, 0, 0): 'R',
    (0, 255, 0): 'G',
}

# P5: B3 BINS VAL   EV BEFORE>AFTER, rows 4..16 from column 29.
P5_ROWS = (
    '02 05-05 C8   05 81>C0',
    '02 05-05 C8   05 81>C0',
    '02 05-05 88   05 81>80',
    '02 05-05 C9   05 81>C1',
    '02 05-05 C8   05 C1>C0',
    '16 05-0C 89   -- 81>--',
    '02 05-05 89   -- 81>--',
    '02 05-05 89   -- 81>--',
    '02 05-05 89   -- 81>--',
    '02 05-05 89   -- 81>--',
    '02 05-05 A8   05 82>A0',
    '02 05-05 98   05 84>90',
    '06 07-09 CE   07 87>C6',
)
P5_FIRST_ROW = 4
P5_COL = 29

# P6: LN DCSR DF, rows 3..20 from column 32.
P6_ROWS = (
    '0002  C0   00', '0002  C0   00', '0002  A0   00', '0002  A0   00',
    '0002  90   00', '0002  90   00',
    '0000  C0   00', '0005  C0   00', '0004  C0   00', '0003  C0   00',
    '0000  A0   00', '0005  A0   00', '0004  A0   00', '0003  A0   00',
    '0000  90   00', '0005  90   00', '0004  90   00', '0003  90   00',
)
P6_FIRST_ROW = 3
P6_COL = 32

PAGES = (1, 2, 3, 4, 5, 6)


def read_ppm(path: Path) -> tuple[int, int, bytes]:
    data = path.read_bytes()
    tokens = []
    pos = 0
    while len(tokens) < 4:
        while pos < len(data) and data[pos] in b' \t\r\n':
            pos += 1
        start = pos
        while pos < len(data) and data[pos] not in b' \t\r\n':
            pos += 1
        tokens.append(data[start:pos])
    pixels = data[pos + 1:]
    if tokens[0] != b'P6' or tokens[3] != b'255':
        raise RuntimeError(f'{path}: unexpected PPM header {tokens!r}')
    w, h = int(tokens[1]), int(tokens[2])
    if len(pixels) != w * h * 3:
        raise RuntimeError(f'{path}: expected {w * h * 3} RGB bytes, got {len(pixels)}')
    return w, h, pixels


def check_p1(present: Path) -> int:
    lines = [''.join(P1_COLOURS.get(line[i:i + 3], '?') for i in range(0, len(line), 3))
             for line in present.read_text().split()]
    code = ''.join(c * 2 for c in P1_CODE)
    full = [i for i, line in enumerate(lines) if code in line]
    if not full:
        print('FAIL P1: colour code not found in the presented frame', flush=True)
        return 1
    x = lines[full[0]].index(code)
    states = []
    for i in range(full[0], len(lines)):
        seg = lines[i][x:x + len(code)]
        if seg == code:
            state = 'code'
        elif seg == '.' * len(code):
            state = 'black'
        else:
            keep = 0
            while keep < len(seg) and seg[keep] == code[keep]:
                keep += 1
            state = f'{keep}{seg[keep:keep + 1] or "-"}{"" if len(set(seg[keep:])) == 1 else "*"}'
        if not states or states[-1][0] != state:
            states.append([state, 0])
        states[-1][1] += 1
    seq = [s for s, _ in states]
    errors = 0
    want_onset = f'{P1_ONSET_DOTS}.'
    want_border = f'{P1_BORDER_DOTS}B'
    if want_onset not in seq:
        errors += 1
        print(f'FAIL P1 onset: hardware keeps {P1_ONSET_DOTS} code dots; rtl line states {states[:8]}', flush=True)
    else:
        i = seq.index(want_onset)
        if i == 0 or i + 2 >= len(seq) or states[i][1] != 1 or seq[i - 1] != 'code' or \
                seq[i + 1] != 'black' or states[i + 1][1] != P1_BLACK_LINES or seq[i + 2] != 'code':
            errors += 1
            print(f'FAIL P1 band: hardware 1 onset line + {P1_BLACK_LINES} black lines; rtl {states[:8]}',
                  flush=True)
    if want_border not in seq:
        errors += 1
        print(f'FAIL P1 border reference: hardware keeps {P1_BORDER_DOTS} code dots; rtl {states}', flush=True)
    print(f'P1/6: onset/band/border-reference {"match" if not errors else "differ"}, {errors} failures',
          flush=True)
    return errors


def check_seam_page(page: int, ppm_path: Path) -> int:
    w, h, pixels = read_ppm(ppm_path)
    errors = 0
    checked_bands = 0
    checked_lines = 0
    for (p, half, y0), bands in SEAM_EXPECTATIONS.items():
        if p != page:
            continue
        for b_idx, (band_val, pre_out, out_dot, mixed, settled) in enumerate(bands):
            want = pre_out + BLANK_DOTS + out_dot + mixed + settled
            start_y = y0 + (2 if b_idx == 0 else b_idx * 16)
            end_y = y0 + (b_idx + 1) * 16
            for y in range(start_y, end_y, 2):
                if y >= h or 385 > w:
                    raise RuntimeError(f'P{page} {half} y={y} out of {w}x{h} PPM bounds')
                base = (y * w + 330) * 3
                got = ''.join(RGB_MAP.get(tuple(pixels[base + 3 * i:base + 3 * i + 3]), '?') for i in range(55))
                if got != want:
                    errors += 1
                    print(f'FAIL P{page} {half} 0x{band_val:02X} y={y}: hardware={want!r} rtl={got!r}', flush=True)
                checked_lines += 1
            checked_bands += 1
    print(f'P{page}/6: {checked_bands}/{checked_bands} bands ({checked_lines} scanlines) checked, '
          f'{errors} failures', flush=True)
    return errors


def check_text(page: int, vram: bytes, rows, first_row: int, col: int) -> int:
    errors = 0
    for i, want in enumerate(rows):
        got = batch_probe.decode_vram_text(vram, first_row + i, col, len(want))
        if got != want:
            errors += 1
            print(f'FAIL P{page} row {i + 1:02d}: hardware={want!r} rtl={got!r}', flush=True)
    print(f'P{page}/6: {len(rows) - errors}/{len(rows)} rows match, {errors} failures', flush=True)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--page', type=int, choices=PAGES, nargs='+', default=list(PAGES))
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/plus-openitems-hardware')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/plus_openitems_hardware', None, present=True)

    base = probe.build(args.out / 'ref', 0).read_bytes()
    if hashlib.sha256(base).hexdigest() != probe.CPR_SHA256:
        raise RuntimeError('rebuilt open-items cartridge differs from photographed plus-openitems-20261208.cpr')

    def run(page: int) -> int:
        work = args.out / f'p{page}'
        start = page - 1
        cpr = probe.build(work, start)
        if cpr.read_bytes() != (base[:probe.START_PAGE_OFFSET] + bytes([start]) + base[probe.START_PAGE_OFFSET + 1:]):
            raise RuntimeError(f'P{page}: START_PAGE selector must be the only difference from photographed CPR')
        prefix = work / f'p{page}'
        if page == 1:
            subprocess.run([str(binary), str(cpr), str(prefix), '30'], check=True)
            return check_p1(Path(f'{prefix}-present.txt'))
        if page in (2, 3, 4):
            subprocess.run([str(binary), str(cpr), str(prefix), '20'], check=True)
            return check_seam_page(page, Path(f'{prefix}.ppm'))
        subprocess.run([str(binary), str(cpr), str(prefix), '2000', '--vram'], check=True)
        vram = Path(f'{prefix}-vram.bin').read_bytes()
        if page == 5:
            return check_text(5, vram, P5_ROWS, P5_FIRST_ROW, P5_COL)
        return check_text(6, vram, P6_ROWS, P6_FIRST_ROW, P6_COL)

    with ThreadPoolExecutor(max_workers=len(args.page)) as pool:
        errors = sum(pool.map(run, args.page))
    return bool(errors)


if __name__ == '__main__':
    sys.exit(main())
