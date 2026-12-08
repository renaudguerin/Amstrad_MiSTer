#!/usr/bin/env python3
"""Replay the photographed 2026-12-08 6128+ follow-up probe (P1-P3) on production T80."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
import plus_batch_probe as batch_probe  # noqa: E402
import plus_followup_probe as probe  # noqa: E402
from plus_hw_probes_sim import build_model  # noqa: E402

# HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-08, Follow-up Probe
# local/inbox/: IMG_4431.HEIC (P1/3: 0->2 and 2->0), IMG_4432.HEIC (P2/3: 2->1
# and 1->0), IMG_4433.HEIC (P3/3: DCSR bit-3 STOP sweep & DI polling).
#
# P1/P2 check displayed RGB (x=330..384) across every split scanline of all 32
# single-bit bands: 6 pre-blank outgoing dots (330..335), 32 blank dots
# (336..367), 1 outgoing blank-exit dot (368), 8 mixed-byte dots (369..376),
# and 8 first settled incoming dots (377..384).
BLANK_DOTS = '.' * 32

SEAM_EXPECTATIONS = {
    (1, 'TOP', 32): (
        (0x80, 'YYY...', '.', 'YYYY....', 'Y.......'),
        (0x40, '...YYY', 'Y', '....Y...', '.Y......'),
        (0x20, 'RRR...', '.', '.....Y..', '..Y.....'),
        (0x10, '...RRR', 'R', '......Y.', '...Y....'),
        (0x08, 'CCC...', '.', '.......Y', '....Y...'),
        (0x04, '...CCC', 'C', '........', '.....Y..'),
        (0x02, 'GGG...', '.', '........', '......Y.'),
        (0x01, '...GGG', 'G', '........', '.......Y'),
    ),
    (1, 'BOT', 168): (
        (0x80, '......', '.', 'Y.......', 'YYYY....'),
        (0x40, 'Y.....', '.', '.Y......', '....YYYY'),
        (0x20, '.Y....', '.', 'R.Y.....', 'RRRR....'),
        (0x10, '..Y...', '.', '.R.Y....', '....RRRR'),
        (0x08, '...Y..', '.', 'C.R.YYYY', 'CCCC....'),
        (0x04, '....Y.', '.', '.C.R....', '....CCCC'),
        (0x02, '.....Y', '.', 'G.C.RRRR', 'GGGG....'),
        (0x01, '......', 'Y', '.G.C....', '....GGGG'),
    ),
    (2, 'TOP', 32): (
        (0x80, '......', '.', 'Y.......', 'YY......'),
        (0x40, 'Y.....', '.', '.Y......', '..YY....'),
        (0x20, '.Y....', '.', '..Y.....', '....YY..'),
        (0x10, '..Y...', '.', '...Y....', '......YY'),
        (0x08, '...Y..', '.', 'C...YY..', 'CC......'),
        (0x04, '....Y.', '.', '.C....YY', '..CC....'),
        (0x02, '.....Y', '.', '..C.....', '....CC..'),
        (0x01, '......', 'Y', '...C....', '......CC'),
    ),
    (2, 'BOT', 168): (
        (0x80, 'Y.....', '.', 'YY......', 'YYYY....'),
        (0x40, '.YY...', '.', '..YY....', '....YYYY'),
        (0x20, '...YY.', '.', 'RR..YYYY', 'RRRR....'),
        (0x10, '.....Y', 'Y', '..RR....', '....RRRR'),
        (0x08, 'C.....', '.', 'CC..RRRR', 'CCCC....'),
        (0x04, '.CC...', '.', '..CC....', '....CCCC'),
        (0x02, '...CC.', '.', 'GG..CCCC', 'GGGG....'),
        (0x01, '.....C', 'C', '..GG....', '....GGGG'),
    ),
}

RGB_MAP = {
    (0, 0, 0): '.',
    (255, 255, 0): 'Y',
    (0, 255, 255): 'C',
    (255, 0, 0): 'R',
    (0, 255, 0): 'G',
}

P3_SEC_B = (
    ('01 B20PAUSE 00 PAUSE 0 (EXACT)', 15, 'C0 C0 80  00', False),
    ('02 B20PAUSE 00 NOP     (CTRL)',  16, 'C0 C0 80  00', False),
    ('03 B20PAUSE 00 PAUSE 0 (+2US)',  17, 'C8 C0 80  02', True),
    ('04 B20PAUSE 00 PAUSE 0 (IX+0)',  18, 'C0 C0 80  00', False),
    ('05 B20PPR PPR0=0F      (EXACT)', 19, 'C0 C0 80  00', False),
    ('06 B20PPR PPR0=07      (CTRL)',  20, 'C0 C0 80  00', False),
)

P3_SEC_A_SUMMARY_HW = '02   FIRST T05- VALC8-'
P3_SEC_A_SUMMARY_OPEN = '00   FIRST T=-- VAL=--'

PAGES = (1, 2, 3)


def read_ppm(path: Path) -> tuple[int, int, bytes]:
    data = path.read_bytes()
    header_end = 0
    tokens = []
    pos = 0
    while len(tokens) < 4:
        while pos < len(data) and data[pos] in b' \t\r\n':
            pos += 1
        start = pos
        while pos < len(data) and data[pos] not in b' \t\r\n':
            pos += 1
        tokens.append(data[start:pos])
    header_end = pos + 1
    if tokens[0] != b'P6' or tokens[3] != b'255':
        raise RuntimeError(f'{path}: unexpected PPM header {tokens!r}')
    w, h = int(tokens[1]), int(tokens[2])
    pixels = data[header_end:]
    if len(pixels) != w * h * 3:
        raise RuntimeError(f'{path}: expected {w * h * 3} RGB bytes, got {len(pixels)}')
    return w, h, pixels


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
            ys = range(start_y, end_y, 2)
            for y in ys:
                if y >= h or 385 > w:
                    raise RuntimeError(f'P{page} {half} y={y} out of {w}x{h} PPM bounds')
                base = (y * w + 330) * 3
                got_chars = []
                for x_off in range(55):
                    rgb = (pixels[base + 3 * x_off], pixels[base + 3 * x_off + 1], pixels[base + 3 * x_off + 2])
                    got_chars.append(RGB_MAP.get(rgb, '?'))
                got = ''.join(got_chars)
                if got != want:
                    errors += 1
                    print(f'FAIL P{page} {half} 0x{band_val:02X} y={y}: hardware={want!r} rtl={got!r}', flush=True)
                checked_lines += 1
            checked_bands += 1
    print(f'P{page}/3: {checked_bands}/{checked_bands} bands ({checked_lines} scanlines) match, {errors} failures',
          flush=True)
    return errors


def check_p3(vram: bytes) -> int:
    errors = 0
    open_diffs = Counter()
    checks = 0

    # Section A: 64 1-us bins (T=00..63)
    for t in range(64):
        checks += 1
        row = 4 + t // 8
        col = 14 + (t % 8) * 5
        got = batch_probe.decode_vram_text(vram, row, col, 2)
        if t != 5:
            want = '81' if t < 5 else 'C0'
            if got != want:
                errors += 1
                print(f'FAIL P3 Sec-A T={t:02d}: hardware={want!r} rtl={got!r}', flush=True)
        else:
            try:
                got_val = int(got, 16)
            except ValueError:
                errors += 1
                print(f'FAIL P3 Sec-A T=05: non-hex rtl={got!r}', flush=True)
                continue
            if (got_val ^ 0xC8) & ~0x08:
                errors += 1
                print(f'FAIL P3 Sec-A T=05: hardware=C8 rtl={got!r}', flush=True)
            elif got_val & 0x08:
                errors += 1
                print(f'XPASS P3 Sec-A T=05 DCSR bit 3: rtl={got!r}', flush=True)
            else:
                open_diffs['Sec-A T=05 DCSR bit 3'] += 1

    # Section A summary line (Row 12)
    checks += 1
    summary = batch_probe.decode_vram_text(vram, 12, 23, len(P3_SEC_A_SUMMARY_HW))
    if summary == P3_SEC_A_SUMMARY_HW:
        errors += 1
        print(f'XPASS P3 Sec-A summary DCSR bit 3: rtl={summary!r}', flush=True)
    elif summary == P3_SEC_A_SUMMARY_OPEN:
        open_diffs['Sec-A summary DCSR bit 3'] += 1
    else:
        errors += 1
        print(f'FAIL P3 Sec-A summary: hardware={P3_SEC_A_SUMMARY_HW!r} rtl={summary!r}', flush=True)

    # Section B: 6 exact B20PAUSE/B20PPR rows (OR1 OR2 POST DF)
    for label, row, want, bit3_open in P3_SEC_B:
        checks += 1
        got = batch_probe.decode_vram_text(vram, row, 40, 12)
        if not bit3_open:
            if got != want:
                errors += 1
                print(f'FAIL P3 {label}: hardware={want!r} rtl={got!r}', flush=True)
        else:
            parts = got.split()
            if len(parts) != 4 or len(got) != 12:
                errors += 1
                print(f'FAIL P3 {label}: malformed rtl={got!r}', flush=True)
                continue
            try:
                or1, or2, post, df = (int(p, 16) for p in parts)
            except ValueError:
                errors += 1
                print(f'FAIL P3 {label}: non-hex rtl={got!r}', flush=True)
                continue
            if ((or1 ^ 0xC8) & ~0x08) or or2 != 0xC0 or post != 0x80:
                errors += 1
                print(f'FAIL P3 {label}: hardware={want!r} rtl={got!r}', flush=True)
            elif (or1 & 0x08) or df != 0:
                errors += 1
                print(f'XPASS P3 {label} DCSR bit 3: rtl={got!r}', flush=True)
            else:
                open_diffs['Sec-B row 03 DCSR bit 3+DF'] += 1

    summary_txt = ', '.join(f'{k}={v}' for k, v in open_diffs.items()) or 'none'
    print(f'P3/3: {checks - errors}/{checks} checks ok, {errors} failures (expected bit-3 diffs: {summary_txt})',
          flush=True)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--page', type=int, choices=PAGES, nargs='+', default=list(PAGES))
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/plus-followup-hardware')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/plus_followup_hardware', None)

    base = probe.build(args.out / 'ref', 0).read_bytes()
    if hashlib.sha256(base).hexdigest() != probe.CPR_SHA256:
        raise RuntimeError('rebuilt follow-up cartridge differs from photographed plus-followup-20261208.cpr')

    def run(page: int) -> int:
        work = args.out / f'p{page}'
        start = page - 1
        cpr = probe.build(work, start)
        if cpr.read_bytes() != (base[:probe.START_PAGE_OFFSET] + bytes([start]) + base[probe.START_PAGE_OFFSET + 1:]):
            raise RuntimeError(f'P{page}: START_PAGE selector must be the only difference from photographed CPR')
        prefix = work / f'p{page}'
        if page in (1, 2):
            subprocess.run([str(binary), str(cpr), str(prefix), '20'], check=True)
            return check_seam_page(page, Path(f'{prefix}.ppm'))
        subprocess.run([str(binary), str(cpr), str(prefix), '300', '--vram'], check=True)
        return check_p3(Path(f'{prefix}-vram.bin').read_bytes())

    with ThreadPoolExecutor(max_workers=len(args.page)) as pool:
        errors = sum(pool.map(run, args.page))
    return bool(errors)


if __name__ == '__main__':
    sys.exit(main())
