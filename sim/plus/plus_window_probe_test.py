#!/usr/bin/env python3
"""Replay the 2026-12-09 6128+ window-edge probe (P1-P4) on production T80.

Reads the presented RGB (production presentation delay and colour
converter, Full profile) at the dots the cartridge marks, and asserts the
readings below.

HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-09, Window-edge Probe,
RetroTINK output photographed (local/captures/plus-window-20261209-hardware/,
SHA256SUMS there): IMG_4441.heic P1/4, IMG_4442-IMG_4444.heic P2/4-P4/4.
Capture guide and reading method:
local/dev/docs/plus/plus-probe-window-2026-12-09.md.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
import plus_window_probe as probe  # noqa: E402
from plus_hw_probes_sim import build_model  # noqa: E402

# The cartridge handed over for capture (local/probes/plus-window-20261209/).
CPR_SHA256 = '2188f7ca36047f3a8a5e8db6a9b7aa734d764e4c2fc2bfef1934445623c156d2'

# P1: per raster line, (left-edge mark shown, right-edge mark shown); line 6
# is (dots of C0=63 shown, dots of C0=49 shown). HARDWARE VERIFIED (IMG_4441):
# the 40489 blank covers C0=48 dot 15 .. C0=63 dot 14, one dot early on both
# edges (rtl/plus/asic_video.v HORIZONTAL_BLANK_DOTS).
P1_EXPECTED = {
    1: (True, False),    # 63.15 shown, 48.15 blanked
    2: (False, True),    # 63.14 blanked, 48.14 shown
    3: (False, True),    # 63.13 blanked, 48.13 shown
    4: (True, False),    # 0.0 shown, 49.0 blanked
    5: (True, False),    # 0.1 shown, 49.1 blanked
    6: (1, 0),           # one trailing dot of C0=63, nothing of C0=49
}

# P2-P4: does the test dot survive on the first black line? HARDWARE
# VERIFIED (IMG_4442-IMG_4444): 62.15, 63.0 and 63.1 all end with the C0=1
# reference, one line above the bar. With IMG_4435 (the eighth 2-dot code
# pixel, C0=62 dots 14-15, still shows) the Full vertical blank starts on
# C0=62 dot 15 (rtl/amstrad_video_presentation.v).
P2_EXPECTED = {2: False, 3: False, 4: False}
P2_BLACK_LINES = 25   # fully black lines after the onset line (IMG_4435)

PAGES = (1, 2, 3, 4)


def lit_lines(present: Path):
    rows = []
    for line in present.read_text().split():
        rows.append({k // 3 for k in range(0, len(line), 3) if line[k:k + 3] != '000'})
    return rows


def check_p1(present: Path) -> int:
    lines = lit_lines(present)
    posts = [16 * c for c in probe.P1_POSTS]
    # Calibrate C0=0 dot 0 (x0) from the dot-0 posts of the band lines.
    # The ruler line also carries every post; char 24 dot 0 is lit only there.
    x0s = {min(row) - posts[0] for row in lines if row
           if all(min(row) - posts[0] + p in row for p in posts) and min(row) - posts[0] + 16 * 24 not in row}
    if len(x0s) != 1:
        print(f'FAIL P1: post grid not found once (x0 candidates {sorted(x0s)})', flush=True)
        return 1
    x0 = x0s.pop()

    def pos(k, char, d, right):
        """Line and x of a test mark for the displayed line whose interior
        (C0=0..47) is present line k. Present lines split at the raw HSYNC
        rise (C0=49), so a left-edge C0=63 dot, fetched by the previous
        raster and shown before this line's C0=0, is on line k left of x0;
        a right-edge C0=48/49 dot ends this displayed line but falls at the
        start of present line k+1."""
        if right:
            return k + 1, x0 + 16 * (char - 64) + d
        return k, x0 + 16 * (char - 64 if char >= 48 else char) + d

    def shown(k, char, d, right=False):
        i, x = pos(k, char, d, right)
        assert 0 <= x < 1024 and i < len(lines), (char, d)
        return x in lines[i]

    band = [all(x0 + p in row for p in posts) for row in lines]
    readings = {}
    for k, row in enumerate(lines[:-1]):
        # The first band line's left edge shows line 79 (text, display
        # enable off at C0=63): read only lines with band data before them.
        if not band[k] or not any(band[max(k - 8, 0):k]):
            continue
        for n, (left, right) in enumerate(probe.P1_RASTERS, 1):
            ref = {x0 + 16 * (probe.P1_REFERENCE_CHAR + (c - 62) % 64) + d for c, d in left}
            ref |= {x0 + 16 * (probe.P1_RIGHT_REFERENCE_CHAR + c - 47) + d for c, d in right}
            window = {x for x in row if x0 + 16 * 20 <= x < x0 + 16 * 34}
            if window != ref:
                continue
            if n == 6:
                got = (sum(shown(k, c, d) for c, d in left), sum(shown(k, c, d, True) for c, d in right))
            else:
                got = (shown(k, *left[0]), shown(k, *right[0], True))
            readings.setdefault(n, set()).add(got)
    errors = 0
    for n, want in P1_EXPECTED.items():
        left, right = probe.P1_RASTERS[n - 1]
        got = readings.get(n, set())
        label = ('C0=63 dots, C0=49 dots' if n == 6 else
                 f'{left[0][0]}.{left[0][1]}, {right[0][0]}.{right[0][1]}')
        if got != {want}:
            errors += 1
            print(f'FAIL P1 L{n} ({label}): expected {want}, rtl {sorted(got)}', flush=True)
        else:
            print(f'P1 L{n} ({label}): {want}', flush=True)
    print(f'P1/4: {len(P1_EXPECTED) - errors}/{len(P1_EXPECTED)} lines match the expected readings',
          flush=True)
    return errors


def check_onset(page: int, present: Path) -> int:
    lines = lit_lines(present)
    char, d = probe.P2_MARKS[page - 2]
    bar = [16 * (c - 64) + k for c in probe.P2_BAR for k in range(16)]
    x0s = set()
    for row in lines:
        if row:
            x = min(row) - bar[0]
            if all(x + b in row for b in bar):
                x0s.add(x)
    if len(x0s) != 1:
        print(f'FAIL P{page}: bar not found once (x0 candidates {sorted(x0s)})', flush=True)
        return 1
    x0 = x0s.pop()

    def at(c, dd):
        return x0 + 16 * (c - 64 if c >= 48 else c) + dd

    bar_x = {x0 + b for b in bar}
    seen_x, blank_x, test_x = at(*probe.P2_CONTROL_SEEN), at(*probe.P2_CONTROL_BLANK), at(char, d)
    full = bar_x | {seen_x, blank_x, test_x}
    kinds = []
    for row in lines:
        if row == full:
            kinds.append('full')
        elif not row:
            kinds.append('black')
        elif bar_x <= row and seen_x in row and blank_x not in row and row <= full:
            kinds.append('onset+' if test_x in row else 'onset-')
        else:
            kinds.append('other')
    # Two cut lines follow the pattern: the vertical blank onset (line 112)
    # and the last band line before the bottom border (display enable ends
    # on C0=0 of line 200), which keeps every dot before C0=0 and is the
    # in-picture reference for "kept".
    onsets = [i for i, k in enumerate(kinds) if k.startswith('onset')]
    errors = 0
    if len(onsets) != 2 or any(kinds[i - 1] != 'full' for i in onsets):
        print(f'FAIL P{page}: onset and border lines after the pattern expected, rtl {onsets}', flush=True)
        return 1
    if kinds[onsets[1]] != 'onset+' or kinds[onsets[1] + 1] == 'full':
        errors += 1
        print(f'FAIL P{page}: the line before the bottom border must keep the test dot', flush=True)
    i = onsets[0]
    band = kinds[i + 1:i + 2 + P2_BLACK_LINES]
    if band != ['black'] * P2_BLACK_LINES + ['full']:
        errors += 1
        print(f'FAIL P{page}: onset + {P2_BLACK_LINES} black lines expected, rtl {band}', flush=True)
    got = kinds[i] == 'onset+'
    if got != P2_EXPECTED[page]:
        errors += 1
        print(f'FAIL P{page} test dot {char}.{d}: expected {"kept" if P2_EXPECTED[page] else "blanked"} '
              f'on the first black line, rtl {"kept" if got else "blanked"}', flush=True)
    print(f'P{page}/4: test dot {char}.{d} {"kept" if got else "blanked"} on the first black line, '
          f'{errors} failures', flush=True)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--page', type=int, choices=PAGES, nargs='+', default=list(PAGES))
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/plus-window-probe')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/plus_window_probe', None, present=True)

    base = probe.build(args.out / 'ref', 0).read_bytes()
    if hashlib.sha256(base).hexdigest() != CPR_SHA256:
        raise RuntimeError('rebuilt window probe differs from the plus-window-20261209.cpr handed over for capture')

    def run(page: int) -> int:
        work = args.out / f'p{page}'
        cpr = probe.build(work, page - 1).read_bytes()
        diff = [i for i, (a, b) in enumerate(zip(base, cpr)) if a != b]
        if len(cpr) != len(base) or len(diff) > 1:
            raise RuntimeError(f'P{page}: START_PAGE selector must be the only difference from the base CPR')
        stem = probe.STEM if page == 1 else f'{probe.STEM}-start{page - 1:02d}'
        prefix = work / f'p{page}'
        subprocess.run([str(binary), str(work / f'{stem}.cpr'), str(prefix), '30'], check=True,
                       stdout=subprocess.DEVNULL)
        present = Path(f'{prefix}-present.txt')
        return check_p1(present) if page == 1 else check_onset(page, present)

    with ThreadPoolExecutor(max_workers=len(args.page)) as pool:
        errors = sum(pool.map(run, args.page))
    # HARDWARE VERIFIED 6128 Plus, RT4K snap 6, 19 Dec 2026
    # (local/dev/docs/plus/rt4k-2026-12-19.md). P9EDGE used cyan to
    # separate the reference marks from the OSD. Same two edges as P1.
    if 1 in args.page:
        work = args.out / 'P9EDGE'
        cart = probe.build(work, cyan=True)
        if hashlib.sha256(cart.read_bytes()).hexdigest() != 'ecb1ed7d259a9ca6a2ee07217208fb40bf87700db9ffc62d3bf9bc2807da6d7c':
            raise RuntimeError('P9EDGE differs from the session kit')
        subprocess.run([binary, cart, work / 'edge', '30'], check=True)
        errors += check_p1(work / 'edge-present.txt')
    return bool(errors)


if __name__ == '__main__':
    sys.exit(main())
