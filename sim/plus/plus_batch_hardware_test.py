#!/usr/bin/env python3
"""Replay the photographed 2026-12-07 6128+ probe batch (P1-P4, P7-P9) on production T80."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
from itertools import chain, groupby
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
import plus_batch_probe as probe  # noqa: E402
from plus_hw_probes_sim import build_model  # noqa: E402

# HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07, Plus Probe Batch
# local/captures/plus-probe-20261207-hardware/: IMG_4419 (P2), IMG_4420 (P3), IMG_4421 (P4), IMG_4424 (P7),
# IMG_4425 (P8). Every expected string below matches the guest VRAM table
# columns in the photographs verbatim.
P2_EXPECTATIONS = (
    ('R2=50 R3L=12 (8C)', 5,  '01AF  53    00'),
    ('R2=50 R3L=13 (8D)', 6,  '01AF  53    00'),
    ('R2=50 R3L=14 (8E)', 7,  '01A7  52    00'),
    ('R2=50 R3L=15 (8F)', 8,  '01A7  52    00'),
    ('R2=51 R3L=11 (8B)', 10, '01AF  53    00'),
    ('R2=51 R3L=12 (8C)', 11, '01AF  53    00'),
    ('R2=51 R3L=13 (8D)', 12, '01A7  52    00'),
    ('R2=51 R3L=14 (8E)', 13, '01A7  52    00'),
)

P3_EXPECTATIONS = (
    ('R2=50 R3L=14 ODD  7', 5,  '018E  50    00'),
    ('R2=50 R3L=14 EVEN 8', 6,  '0196  51    00'),
    ('R2=50 R3L=14 PARK28', 7,  '0196  51    00'),
    ('R2=50 R3L=13 ODD  7', 9,  '0197  51    00'),
    ('R2=50 R3L=13 EVEN 8', 10, '019F  52    00'),
    ('R2=50 R3L=13 PARK28', 11, '019F  52    00'),
)

P4_EXPECTATIONS = (
    ('R2=40 R3L=13 R3H=1', 5,  '0044  00'),
    ('R2=40 R3L=13 R3H=2', 6,  '000C  00'),
    ('R2=40 R3L=13 R3H=3', 7,  '000C  00'),
    ('R2=40 R3L=13 R3H=4', 8,  '000C  00'),
    ('R2=40 R3L=13 R3H=8', 9,  '000C  00'),
    ('R2=46 R3L=14 R3H=1', 11, '0044  00'),
    ('R2=46 R3L=14 R3H=2', 12, '000C  00'),
    ('R2=46 R3L=14 R3H=8', 13, '000C  00'),
)

P7_COLD_EXPECTATIONS = (
    ('COLD0 (~3L pre-52)', 10, '80'),
    ('COLD1 (post-PRI)',   34, '80'),
    ('COLD2 (post-52L)',   58, '80'),
)

P7_STOP_EXPECTATIONS = (
    ('B20PAUSE PPR0=00 (6C0F)', 10, 'C0 C0 80   00'),
    ('B20PPR PPR0=0F (6C0F)',   11, 'C0 C0 80   00'),
    ('B20PAUSE (HL)',           12, 'C0 C0 80   00'),
    ('B20PAUSE (IX+0)',         13, 'C0 C0 80   00'),
    ('B20PAUSE (IX+8)',         14, 'C0 C0 80   00'),
    ('B20PAUSE VRAM=00',        15, 'C0 C0 80   00'),
    ('B20PAUSE VRAM=FF',        16, 'C0 C0 80   00'),
    ('B20PAUSE IDLE',           17, '80 80 80   00'),
)

P8_EXPECTATIONS = (
    ('01 BASE', 5,  '0000  C0   00'),
    ('02 REP0', 6,  '0001  C0   00'),
    ('03 REP1', 7,  '0001  C0   00'),
    ('04 REP2', 8,  '0003  C0   00'),
    ('05 REP3', 9,  '0005  C0   00'),
    ('06 REP4', 10, '0007  C0   00'),
    ('07 CMB1', 12, '0004  C0   00'),
    ('08 CMB2', 13, '0003  C0   00'),
    ('09 CMB3', 14, '0000  C0   00'),
)

PAGES = (1, 2, 3, 4, 7, 8, 9)


# HARDWARE VERIFIED on the original CPC 6128 Plus, 7 December 2026.
# local/captures/plus-probe-20261207-hardware/IMG_4417.HEIC shows three
# green dashes before recovery in P1's 29-pulse burst. The converter lost
# sync, so neither absolute widths nor the opposite edge are an oracle.
def check_release(lines):
    # Raw HS splits each dash across capture records. Join them in beam
    # order before counting the short green runs between two wide bars.
    runs = [len(list(group)) for colour, group in groupby(chain.from_iterable(lines))
            if colour == '0f0']
    # A 2 us pulse interval is 32 dots. Only the four Band 1 bursts
    # contain short green runs. The later reference bars are all wider.
    bursts = []
    dashes = []
    for width in runs:
        if width <= 32:
            dashes.append(width)
        elif dashes:
            bursts.append(dashes)
            dashes = []
    # Across three photographed lines the shortest dash is 56 pixels
    # and the longest 79. Require comparable widths even allowing a 2:1
    # stretch. The old tail hold leaves a single green dot in slot one.
    print(f'P1/9: green dash widths before recovery {bursts}', flush=True)
    return int(bool(dashes) or len(bursts) != 4 or
               any(len(b) != 3 or 2 * min(b) < max(b) for b in bursts))


# HARDWARE VERIFIED on the same machine, IMG_4429.HEIC and IMG_4416.MOV.
# Only the last four 2->0 bands survive the tearing. IMG_4431.HEIC
# (follow-up P1) resolves their one outgoing dot and eight mixed dots.
def check_split(lines):
    # R0=31, alternating R2=20/14. The short HS-to-HS interval is
    # 26 characters. Only the lower 64 intervals belong to the bottom half.
    short = [row for row in lines if len(row) == 26 * 16]
    if len(short) != 128:
        print(f'FAIL P9: expected two groups of 64 short intervals, got {len(short)}')
        return 1
    palette = {'000': '.', 'ff0': 'Y', '0ff': 'C', 'f00': 'R', '0f0': 'G'}
    rows = [''.join(palette.get(c, '?') for c in r[:60]) for r in short[64:]]
    # Capture origin is raw HS rise. Identify the eight rows for each
    # byte by the two outgoing Mode 2 copies immediately before blank.
    errors = 0
    for bit, want in enumerate(('.C.R.YYYY', '..C.R....', '.G.C.RRRR', 'Y.G.C....')):
        pattern = '.' * bit + 'Y' + '.' * (7 - bit)
        # The 32-dot blank spans samples 19..50 in raw HS coordinates.
        seams = [r[51:60] for r in rows if r.startswith(pattern * 2)]
        if seams != [want] * 8:
            print(f'FAIL P9 {8 >> bit:02X}: expected 8 x {want}, got {seams}')
            errors += 1
    print(f'P9/9: {4 - errors}/4 readable reverse bands match', flush=True)
    return errors


def check_page(page: int, vram: bytes) -> int:
    errors = 0
    checks = []
    if page == 2:
        checks = [(lbl, row, 20, 14, want) for lbl, row, want in P2_EXPECTATIONS]
    elif page == 3:
        checks = [(lbl, row, 23, 14, want) for lbl, row, want in P3_EXPECTATIONS]
    elif page == 4:
        checks = [(lbl, row, 24, 8, want) for lbl, row, want in P4_EXPECTATIONS]
    elif page == 7:
        checks = [(lbl, 4, col, 2, want) for lbl, col, want in P7_COLD_EXPECTATIONS]
        checks += [(lbl, row, 43, 13, want) for lbl, row, want in P7_STOP_EXPECTATIONS]
    elif page == 8:
        checks = [(lbl, row, 41, 13, want) for lbl, row, want in P8_EXPECTATIONS]

    for lbl, row, col, width, want in checks:
        got = probe.decode_vram_text(vram, row, col, width)
        if got != want:
            errors += 1
            print(f'FAIL P{page} {lbl}: hardware={want!r} rtl={got!r}', flush=True)
    print(f'P{page}/9: {len(checks) - errors}/{len(checks)} match, {errors} failures', flush=True)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--page', type=int, choices=PAGES, nargs='+', default=list(PAGES))
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/plus-batch-hardware')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/plus_batch_hardware', None, present=True)

    base = probe.build(args.out / 'ref', 0).read_bytes()
    if hashlib.sha256(base).hexdigest() != probe.CPR_SHA256:
        raise RuntimeError('rebuilt batch cartridge differs from photographed plus-batch-20261207.cpr')

    def run(page: int) -> int:
        work = args.out / f'p{page}'
        start = page - 1
        cpr = probe.build(work, start)
        if cpr.read_bytes() != (base[:probe.START_PAGE_OFFSET] + bytes([start]) + base[probe.START_PAGE_OFFSET + 1:]):
            raise RuntimeError(f'P{page}: START_PAGE selector must be the only difference from photographed CPR')
        prefix = work / f'p{page}'
        if page in (1, 9):
            subprocess.run([str(binary), str(cpr), str(prefix), '50'], check=True)
            lines = [[line[i:i + 3] for i in range(0, len(line), 3)]
                     for line in Path(f'{prefix}-present.txt').read_text().split()]
            return check_release(lines) if page == 1 else check_split(lines)
        subprocess.run([str(binary), str(cpr), str(prefix), '300', '--vram'], check=True)
        return check_page(page, Path(f'{prefix}-vram.bin').read_bytes())

    with ThreadPoolExecutor(max_workers=len(args.page)) as pool:
        errors = sum(pool.map(run, args.page))
    return bool(errors)


if __name__ == '__main__':
    sys.exit(main())
