#!/usr/bin/env python3
"""Replay the five photographed B20 cartridges on production T80."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
from b20_dma_probe import IMAGES, build
from plus_hw_probes_sim import build_model

# HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-06, B20 cartridges.
# local/captures/hardware-session-2026-12-06/plus-6128plus/:
# IMG_4395 (PPR), IMG_4396 and IMG_4397 (identical PAUSE runs),
# IMG_4398 (REPEAT), IMG_4399 (DCSR), IMG_4400 (COLLIDE).
# The stopped enable/INT bits are checked even on rows with open DCSR bits.
TIMING = {
    'ppr': (
        ('RAM 07',        '00 81 81 C0 00 57'),
        ('PPR0 07',       '00 81 81 C0 00 46'),
        ('PPR0 00',       '00 81 81 C0 00 0A'),
        ('PPR1 07',       '00 81 81 C0 00 57'),
        ('PPR0 0F',       '00 81 81 C8 00 8A'),
        ('RAM 07 REPEAT', '00 81 81 C0 00 57'),
    ),
    'pause': (
        ('00 NOP',     '00 80 81 C0 00 06'),
        ('00 PAUSE 0', '00 80 81 C8 00 06'),
        ('00 PAUSE 1', '00 80 81 C0 00 07'),
        ('00 PAUSE 3', '00 80 81 C0 00 0F'),
        ('07 NOP',     '00 80 81 C0 00 06'),
        ('07 PAUSE 0', '00 80 81 C0 00 06'),
        ('07 PAUSE 1', '00 80 81 C0 00 24'),
        ('07 PAUSE 3', '00 80 81 C0 00 69'),
    ),
    'repeat': (
        ('NOP NOP',         '00 80 81 C0 00 0F'),
        ('REPEAT 0',        '00 80 81 C0 00 0F'),
        ('REPEAT 1',        '00 80 81 C0 00 0F'),
        ('REPEAT 2 THEN 0', '00 80 81 C0 00 14'),
        ('REPEAT 2 THEN 1', '00 80 81 C0 00 13'),
    ),
}
DCSR = (
    ('AUTO', '80 80 C0 C0 C0 00 00 00 40 00 01'),
    ('MAN',  '00 00 40 40 40 40 40 00 40 00 01'),
)


def rows(name, ram):
    if name in TIMING:
        columns = 'ER BW AW ST' if name == 'ppr' else 'ER PR AR ST'
        for i, (label, photo) in enumerate(TIMING[name]):
            yield label, columns, bytes.fromhex(photo), ram[6*i:6*i+6]
    elif name == 'dcsr':
        for i, (label, photo) in enumerate(DCSR):
            yield (label, 'PRE BF PD PF BK IS PO C1 RE C2 CT',
                   bytes.fromhex(photo), ram[11*i:11*i+11])
    else:
        for i in range(64):
            delay, fine = 0x28 + i // 4, i % 4
            photo = bytes.fromhex('81 80 00' if (delay, fine) == (0x37, 2) else '81 C0 00')
            yield f'{delay:02X}/F{fine}', 'PRE POST ER', photo, ram[0x100+3*i:0x103+3*i]


def check(name, ram):
    if len(ram) != 0x200 or ram[0x30] != 0xa5:
        raise RuntimeError(f'{name}: incomplete or invalid guest RAM result')
    errors = 0
    open_cells = Counter()
    for i, (label, columns, photo, observed) in enumerate(rows(name, ram)):
        for col, want, got in zip(columns.split(), photo, observed):
            # Only the photographed high bits listed here are expected failures.
            # Other bits in those same bytes must still match.
            open_bits = (want & 0x88) if col not in ('ER', 'CT') else 0
            for bit in (0x80, 0x08):
                if open_bits & bit:
                    if got & bit:
                        errors += 1
                        print(f'XPASS {name} {label} {col} bit {bit:02X}')
                    else:
                        open_cells[f'DCSR bit {bit.bit_length() - 1}'] += 1
            if (got ^ want) & ~open_bits:
                errors += 1
                print(f'FAIL {name} {label} {col}: hardware={want:02X} rtl={got:02X}')
        if name not in TIMING:
            continue
        got_count = int.from_bytes(observed[4:], 'big')
        want_count = int.from_bytes(photo[4:], 'big')
        if i == 0:
            got_base, want_base = got_count, want_count
        got_delta, want_delta = got_count - got_base, want_count - want_base
        # The photos and probe procedures compare relative timing. A loop
        # samples a continuous interval, so allow one poll of quantization.
        # The REPEAT 0/1 controls match NOP NOP exactly in IMG_4398.
        tolerance = 0 if name == 'repeat' and i <= 2 else 1
        matches = abs(got_delta - want_delta) <= tolerance
        expected_failure = name == 'repeat' and i >= 2
        if not matches or expected_failure:
            if expected_failure and not matches:
                result = 'XFAIL'
                open_cells['REPEAT polls'] += 1
            else:
                result = 'XPASS' if expected_failure else 'FAIL'
                errors += 1
            print(f'{result} {name} {label}: poll delta hardware={want_delta:+d} rtl={got_delta:+d}')
    open_summary = ', '.join(f'{count} {label}' for label, count in open_cells.items()) or 'none'
    print(f'B20{name.upper()}: {errors} failures, expected differences: {open_summary}', flush=True)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--case', choices=IMAGES, nargs='+', default=tuple(IMAGES))
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/b20-dma-hardware')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/b20_dma_hardware', None)

    def run(name):
        work = args.out / name
        cpr = build(work, name)
        prefix = work / name
        subprocess.run([str(binary), str(cpr), str(prefix), '120', '--b20'], check=True)
        return check(name, Path(f'{prefix}-b20-results.bin').read_bytes())

    with ThreadPoolExecutor(max_workers=4) as pool:
        return bool(sum(pool.map(run, args.case)))


if __name__ == '__main__':
    sys.exit(main())
