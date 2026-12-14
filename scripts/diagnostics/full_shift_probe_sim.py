#!/usr/bin/env python3
"""Predict every Full SHIFT probe photo (2026-12-14) under the current model.

Classic: FSHIFT.BIN entered at &1000 from a 64K SNA on the production
classic owners (sim/classic_mode_boundary_top.sv), CRTC0 and CRTC1, Full.
Plus: the CPR on production T80/ASIC with the presentation chain
(plus_hw_probes_sim.build_model(present=True)).
Prints the readings the capture sheet asks for and writes one PPM per
machine and page. Predictions, not hardware expectations: nothing here is
HARDWARE VERIFIED until the photos are read
(local/dev/docs/investigations/full-shift-probe-2026-12-14.md).
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
import full_shift_probe as probe  # noqa: E402

CLASSIC_BIN = ROOT / 'sim/obj_dir/classic_mode_boundary/full_shift_probe_classic'
CLASSIC_FRAME = 12
PLUS_FRAMES = 30
RED = (15, 0, 0)


def snapshot(code):
    sna = bytearray(0x10100)
    sna[:8] = b'MV - SNA'
    sna[0x10] = 2
    sna[0x21:0x26] = bytes.fromhex('f0 bf 00 10 01')  # SP, PC=&1000, IM 1
    sna[0x40:0x43] = bytes([0x8e, 0, 2])
    crtc = bytes([63, 40, 46, 0x86, 38, 0, 25, 30, 0, 7, 0, 0, 0x30, 0])
    sna[0x43:0x43 + len(crtc)] = crtc
    sna[0x59], sna[0x6b], sna[0x6d] = 0x82, 64, 1
    sna[0x1100:0x1100 + len(code)] = code
    return bytes(sna)


def classic_lines(code, crtc):
    out = subprocess.run([str(CLASSIC_BIN), str(crtc), str(CLASSIC_FRAME)], input=snapshot(code),
                         capture_output=True, check=True).stdout.decode().split('\n')
    rows = []
    for text in filter(None, out):
        c4, c9, dots = text.split(' ', 2)
        rgb = [ord(c) - 48 for c in dots]
        # 2 bits per channel; scale to 4 bits for one colour space. A line
        # starts at the raw HSYNC rise of CRTC line L and shows paper line L+1.
        rows.append((8 * int(c4) + int(c9) + 1, [((v >> 4 & 3) * 5, (v >> 2 & 3) * 5, (v & 3) * 5) for v in rgb]))
    return rows


def plus_lines(binary, cpr, prefix):
    subprocess.run([str(binary), str(cpr), str(prefix), str(PLUS_FRAMES)], check=True,
                   stdout=subprocess.DEVNULL)
    lines = Path(f'{prefix}-present.txt').read_text().split()
    rgb = [[tuple(int(t[k + i], 16) for i in range(3)) for k in range(0, len(t), 3)] for t in lines]
    # Paper line 0 is eight lines above the first ruler raster (row 1): the
    # first of six lines with the same ten or more posts (text has fewer
    # repeats).
    marks = [posts(row) for row in rgb]
    first = next(i for i in range(len(rgb) - 6)
                 if len(marks[i]) >= 10 and all(marks[i + j] == marks[i] for j in range(6)))
    return [(i - first + 8, row) for i, row in enumerate(rgb)]


def runs(row, colour=None):
    out, start = [], None
    for x, v in enumerate(row + [(0, 0, 0)]):
        lit = v != (0, 0, 0) if colour is None else v == colour
        if lit and start is None:
            start = x
        elif not lit and start is not None:
            out.append((start, x - start))
            start = None
    return out


def posts(row):
    return [x for x, n in runs(row) if n == 1]


def centre_bar(row):
    bars = [x for x, n in runs(row) if n == 2]
    return bars[0] if len(bars) == 1 else None


def read(lines, plus):
    """Per paper line: centre-bar x (dots from the raw HSYNC rise)."""
    bar = {y: centre_bar(row) for y, row in lines if 8 <= y < 192}
    readings = {'bar': bar}
    # Vernier pairs: upper row rasters 2-7 and lower row rasters 0-5 are
    # complete scales; report the index k where the two tick lists meet.
    by_y = dict(lines)
    coincide = []
    for upper, lower, _, _ in probe.VERNIERS:
        up = posts(by_y[8 * upper + 4])
        lo = posts(by_y[8 * lower + 2])
        hits = [k for k in range(min(len(up), len(lo))) if up[k] == lo[k]] \
            if len(up) == len(lo) == probe.VERNIER_TICKS else None
        coincide.append(hits)
    readings['vernier'] = coincide
    if plus:
        gaps = []
        for y0 in probe.SPRITE_YS:
            row = by_y[y0 + 3]
            red = runs(row, RED)
            white = [x for x, n in runs(row, (15, 15, 15)) if n == 1]
            left = [x for x in white if red and x < red[0][0]]
            gaps.append((red[0][0] - left[-1] - 1, red[0][1]) if red and left else None)
        readings['sprite'] = gaps
    return readings


def band_summary(bar, reference):
    """Contiguous runs of equal bar displacement: (first line, last line, dots)."""
    out = []
    for y in sorted(bar):
        if bar[y] is None:
            continue
        d = bar[y] - reference
        if out and out[-1][2] == d and out[-1][1] in (y - 1, y - 2):
            out[-1][1] = y
        else:
            out.append([y, y, d])
    return [tuple(b) for b in out]


def write_ppm(path, lines):
    width = max(len(row) for _, row in lines)
    data = bytearray()
    for _, row in lines:
        for r, g, b in row + [(0, 0, 0)] * (width - len(row)):
            data += bytes((r * 17, g * 17, b * 17))
    path.write_bytes(f'P6\n{width} {len(lines)}\n255\n'.encode() + data)


def report(name, pages):
    reference = pages[1]['bar']
    ref_x = next(x for x in reference.values() if x is not None)
    print(f'{name}: centre bar at x={ref_x} on P2 (R3=6), dots right of the raw HSYNC rise', flush=True)
    bands = band_summary(pages[0]['bar'], ref_x)
    print(f'  P1 bands (first line, last line, displacement): {bands}', flush=True)
    print(f'  P1 vernier coincidence k per change 6>5, 5>4, 4>6: {pages[0]["vernier"]} '
          f'(model {probe.VERNIER_INDEX}; each k off 8 is one dot)', flush=True)
    for page in (1, 2, 3):
        values = {x for x in pages[page]['bar'].values() if x is not None}
        print(f'  P{page + 1} R3={probe.WIDTHS[page][0]}: bar displacement '
              f'{sorted(v - ref_x for v in values)}', flush=True)
    if 'sprite' in pages[0]:
        for page in range(4):
            print(f'  P{page + 1} sprite (gap after bar, red width) per sprite: {pages[page]["sprite"]}',
                  flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/full-shift-probe/sim')
    parser.add_argument('--plus-binary', type=Path, help='existing plus_hw_probes_sim built with present=True')
    parser.add_argument('--no-plus', action='store_true')
    args = parser.parse_args()
    out = args.out.resolve()
    subprocess.run(['make', '-C', str(ROOT / 'sim'), str(CLASSIC_BIN.relative_to(ROOT / 'sim'))],
                   check=True, stdout=subprocess.DEVNULL)
    jobs = {}
    with ThreadPoolExecutor() as pool:
        for page in range(probe.PAGE_COUNT):
            _, code = probe.build_classic(out / f'classic-p{page + 1}', page)
            for crtc in (0, 1):
                jobs[(f'classic CRTC{crtc}', page)] = pool.submit(classic_lines, code, crtc)
        if not args.no_plus:
            from plus_hw_probes_sim import build_model
            binary = args.plus_binary or build_model(ROOT / 'sim/plus/obj_dir/full_shift_probe', None,
                                                     present=True)
            for page in range(probe.PAGE_COUNT):
                work = out / f'plus-p{page + 1}'
                cpr = probe.build_plus(work, page)
                jobs[('Plus CRTC3', page)] = pool.submit(plus_lines, binary, cpr, work / 'plus')
        results = {key: job.result() for key, job in jobs.items()}
    for name in dict.fromkeys(key[0] for key in results):
        pages = []
        for page in range(probe.PAGE_COUNT):
            lines = results[(name, page)]
            write_ppm(out / f'{name.split()[-1].lower()}-p{page + 1}.ppm', [(y, row) for y, row in lines])
            pages.append(read(lines, name.startswith('Plus')))
        report(name, pages)


if __name__ == '__main__':
    main()
