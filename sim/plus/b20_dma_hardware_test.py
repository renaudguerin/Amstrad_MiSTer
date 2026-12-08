#!/usr/bin/env python3
"""Replay the five photographed B20 cartridges on production T80."""
import argparse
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
# Every DCSR bit is exact except bit 3 in ST cells (see check()).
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
    for i, (label, columns, photo, observed) in enumerate(rows(name, ram)):
        for col, want, got in zip(columns.split(), photo, observed):
            # DCSR bit 3 is the 1 us DMA execute flag (Open-items P5/6). ST is
            # the first poll that sees the channel stopped; it reads C8 only
            # if that poll lands in the STOP's execute bin. The VSYNC sync
            # and ~15 us poll loop leave that phase unreproduced: poll counts
            # match only to +-1, the hardware's DI copies of these lists read
            # C0 (follow-up P3/3 Sec-B rows 01 and 05, IMG_4433), and this
            # replay's two identical RAM 07 trials differ. Bit 3 is asserted
            # by the 1 us DI sweeps (plus-followup-hardware P3,
            # plus-openitems-hardware P5) instead.
            mask = 0xF7 if col == 'ST' else 0xFF
            if (got ^ want) & mask:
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
        if abs(got_delta - want_delta) > tolerance:
            errors += 1
            print(f'FAIL {name} {label}: poll delta hardware={want_delta:+d} rtl={got_delta:+d}')
    print(f'B20{name.upper()}: {errors} failures', flush=True)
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
