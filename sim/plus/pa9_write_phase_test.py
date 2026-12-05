#!/usr/bin/env python3
"""Original-Plus PA9 DMA enable write-phase records.

Runs PA9 page 1 through the production T80/ASIC fixture
(plus_hw_probes_sim --overlap) and compares every photographed field.

HARDWARE VERIFIED: original CPC 6128 Plus, PA9 V1 cartridge
(sha256 1227d4f5...e0e2c3), photographed 2026-12-05: page 1 IMG_4391
(sha256 fa936f2c...e1a7), private capture folder
local/captures/pa9-write-phase-probe/hardware-6128plus-2026-12-05/.
Every row showed DF=00 RP=08 FL=00 (eight identical repetitions).
LD (nn),A, LD (HL),A and LD (IX+0),n all started the lists on the current
line when their write M-cycle fell in C53 and on the next line from C54.
The expectations below are those photographed records, not simulator output.

The page also runs with --contend (see pa8_dma_aperture_test.py): SDRAM
latency must not change which DMA word executes for any write shape.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
import pa9_write_phase
import plus_hw_probes_sim
from pa8_dma_aperture_test import BOTH, page1_fields

CPR_SHA256 = '1227d4f5b338fb2c248a4ca9e5c3f51da87535dddc99bd33cfdbbc45c1e0e2c3'

# Page 1 (PA9-A): LN C0 DT N V1 S1 V2 S2 PO, as photographed. DT is measured
# from the REF LD(NN),A row; the IX instruction takes one more microsecond.
PRI = ('01', '06', '80', 'FF', 'FF', '80')
PAGE1 = [
    ('REF LD(NN),A', '+0', 52, '+000', PRI),
    ('REF LD(HL),A', '+0', 52, '+000', PRI),
    ('REF LD(IX),N', '+0', 51, '-001', PRI),
    ('NN C53', '+0', 56, '+004', BOTH),
    ('NN C54', '+1', 56, '+068', BOTH),
    *[(f'HL C{c}', '+0', 56, '+004', BOTH) for c in (51, 52, 53)],
    *[(f'HL C{c}', '+1', 56, '+068', BOTH) for c in (54, 55)],
    *[(f'IX C{c}', '+0', 55, '+003', BOTH) for c in (50, 51, 52, 53)],
    *[(f'IX C{c}', '+1', 55, '+067', BOTH) for c in (54, 55, 56)],
]
assert [label.replace(' ', '') for label, *_ in PAGE1[3:]] == \
    [label.replace(' ', '') for label, *_ in pa9_write_phase.P0_ROWS[3:]]


def check(path, tag):
    data = json.loads(path.read_text())
    if data['page'] != 0 or data['status'] != 0x80 or len(data['records']) < len(PAGE1):
        raise RuntimeError(f'{path}: incomplete or wrong page')
    failures = 0
    for (label, *want), got in zip(PAGE1, page1_fields(data['records'], len(PAGE1))):
        want = (*want, ('00', '08', '00'))
        if tuple(got) != want:
            failures += 1
            print(f'FAIL page=1{tag} {label}: hardware={want} rtl={tuple(got)}', flush=True)
    print(f'page 1{tag}: {len(PAGE1) - failures}/{len(PAGE1)} hardware records match', flush=True)
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/pa9-write-phase/regression')
    parser.add_argument('--cxx', default=None)
    parser.add_argument('--no-build', action='store_true')
    args = parser.parse_args()
    obj = ROOT / 'sim/plus/obj_dir/pa9_write_phase'
    binary = obj / 'plus_hw_probes_sim' if args.no_build else plus_hw_probes_sim.build_model(obj, args.cxx)
    args.out.mkdir(parents=True, exist_ok=True)
    cpr = pa9_write_phase.build(args.out / '00', 0)
    if hashlib.sha256(cpr.read_bytes()).hexdigest() != CPR_SHA256:
        raise RuntimeError('cartridge differs from the original-Plus hardware input')

    def run(contend):
        prefix = args.out / ('00-contend' if contend else '00')
        subprocess.run([str(binary), str(cpr), str(prefix), '400', '--overlap',
                        *(['--contend'] if contend else [])], check=True)
        return check(Path(f'{prefix}-overlap-results.json'), ' contend' if contend else '')

    with ThreadPoolExecutor(max_workers=2) as pool:
        failures = sum(pool.map(run, (False, True)))
    total = 2 * len(PAGE1)
    print(f'pa9-write-phase: {total - failures} passed, {failures} failed', flush=True)
    return int(failures != 0)


if __name__ == '__main__':
    sys.exit(main())
