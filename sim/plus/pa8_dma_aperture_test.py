#!/usr/bin/env python3
"""Original-Plus PA8 DMA enable aperture and IC116 acknowledge records.

Runs the PA8 cartridge through the production T80/ASIC fixture
(plus_hw_probes_sim --overlap) and compares every photographed field.

HARDWARE VERIFIED: original CPC 6128 Plus, PA8 V1 cartridge
(sha256 ae192bdb...9fb2d), photographed 2026-12-05: page 1 IMG_4389,
page 2 IMG_4390, private capture folder
local/captures/pa8-dma-aperture-probe/hardware-6128plus-2026-12-05/.
Every row showed DF=00 RP=08 FL=00 (eight identical repetitions).
The expectations below are those photographed records, not simulator output.

Page 1 also runs with --contend: once DCSR changes during the DMA first fetch
cycle, tape reads take every SDRAM slot until that cycle closes. The same
hardware records must result, so SDRAM latency cannot change which DMA word
executes.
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
import pa8_dma_aperture
import plus_hw_probes_sim

# Page 1 runs from the photographed cartridge. Page 2 uses the same program
# built with START_PAGE=1, so the fixture needs no key press to reach it.
CPR_SHA256 = {
    0: 'ae192bdb5a51bcdda63b7464886eb5f0054699b6a081057af41301b514f9fb2d',
    1: 'cca14618d7b9315c9cf74d1c4075898c624017a56160a2c45f3d9a54e2fdfee4',
}

# Page 1 (PA8-A): LN C0 DT N V1 S1 V2 S2 PO, as photographed.
D1 = ('01', '02', '00', 'FF', 'FF', '00')
D2 = ('01', '00', '00', 'FF', 'FF', '00')
BOTH = ('02', '00', '20', '02', '00', '00')
PAGE1 = [
    ('PRI=10 REF',  '+0', 52, '+000', ('01', '06', '80', 'FF', 'FF', '80')),
    ('EARLY DMA1',  '+0', 55, '+003', D1),
    ('EARLY DMA2',  '+0', 55, '+003', D2),
    ('EARLY BOTH',  '+0', 56, '+004', BOTH),
    ('EARLY PAUSE', '+1', 56, '+068', BOTH),
    ('BOTH C50 -2', '+0', 56, '+004', BOTH),
    ('BOTH C51 -1', '+0', 56, '+004', BOTH),
    ('BOTH C52  0', '+0', 56, '+004', BOTH),
    ('BOTH C53 +1', '+0', 56, '+004', BOTH),
    ('BOTH C54 +2', '+1', 56, '+068', BOTH),
    ('DMA1 C51 -1', '+0', 55, '+003', D1),
    ('DMA1 C52  0', '+0', 55, '+003', D1),
    ('DMA1 C53 +1', '+0', 55, '+003', D1),
    ('DMA2 C51 -1', '+0', 55, '+003', D2),
    ('DMA2 C52  0', '+0', 55, '+003', D2),
    ('DMA2 C53 +1', '+0', 55, '+003', D2),
    ('PAUSE C51 -1', '+1', 56, '+068', BOTH),
    ('PAUSE C52  0', '+1', 56, '+068', BOTH),
    ('PAUSE C53 +1', '+1', 56, '+068', BOTH),
]

# Page 2 (PA8-B): N VEC TAG DCSR PC B3I B3P PO, as photographed.
SONIC0 = ('01', '04', 'SPL', '80', '9831', '31', '97', '80')
SONIC1 = ('01', '06', 'RAS', '80', 'A831', '31', '97', '80')
PAGE2 = [
    *[(f'SONIC A13=0 {d:+d}', SONIC0) for d in range(-2, 3)],
    *[(f'SONIC A13=1 {d:+d}', SONIC1) for d in range(-2, 3)],
    ('WR(DE) A13=0', ('01', '04', 'SPL', '80', '9830', '31', '31', '80')),
    ('WR(DE) A13=1', ('01', '06', 'RAS', '80', 'A830', '31', '31', '80')),
    ('HALT A13=0',   ('01', '06', 'RAS', '80', '9830', '31', '31', '80')),
    ('NOP A13=0',    ('01', '06', 'RAS', '80', '9830', '31', '31', '80')),
]
TAG = {4: 'SPL', 6: 'RAS'}


def h(v):
    return f'{v:02X}'


def stability(r):
    # DF, RP, FL as printed by the cartridge.
    return (h(r[13]), h(r[14]), h(r[3]))


def page1_fields(records, rows=len(PAGE1)):
    ref = records[0][1] | records[0][2] << 8
    fields = []
    for r in records[:rows]:
        dt = ((r[1] | r[2] << 8) - ref + 0x8000) % 0x10000 - 0x8000
        pos = dt + 52
        fields.append((f'+{pos // 64}', pos % 64, f'{dt:+04d}',
                       tuple(h(r[i]) for i in (0, 4, 5, 6, 7, 8)), stability(r)))
    return fields


def page2_fields(records):
    return [((h(r[0]), h(r[4]), TAG.get(r[4], '???'), h(r[5]), f'{r[1] | r[2] << 8:04X}',
              h(r[6]), h(r[7]), h(r[8])), stability(r)) for r in records[:len(PAGE2)]]


def check(path, page, tag=''):
    data = json.loads(path.read_text())
    expected = PAGE1 if page == 0 else PAGE2
    if data['page'] != page or data['status'] != 0x80 or len(data['records']) < len(expected):
        raise RuntimeError(f'{path}: incomplete or wrong page')
    actual = page1_fields(data['records']) if page == 0 else page2_fields(data['records'])
    failures = 0
    for (label, *want), got in zip(expected, actual):
        want = (*want, ('00', '08', '00'))
        if tuple(got) != want:
            failures += 1
            print(f'FAIL page={page + 1}{tag} {label}: hardware={want} rtl={tuple(got)}', flush=True)
    print(f'page {page + 1}{tag}: {len(expected) - failures}/{len(expected)} hardware records match', flush=True)
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/pa8-dma-aperture/regression')
    parser.add_argument('--cxx', default=None)
    parser.add_argument('--no-build', action='store_true')
    args = parser.parse_args()
    obj = ROOT / 'sim/plus/obj_dir/pa8_dma_aperture'
    binary = obj / 'plus_hw_probes_sim' if args.no_build else plus_hw_probes_sim.build_model(obj, args.cxx)
    args.out.mkdir(parents=True, exist_ok=True)
    cartridges = []
    for page in range(2):
        cpr = pa8_dma_aperture.build(args.out / f'{page:02d}', page,
                                     labels=pa8_dma_aperture.HARDWARE_V1_LABELS)
        if hashlib.sha256(cpr.read_bytes()).hexdigest() != CPR_SHA256[page]:
            raise RuntimeError('cartridge differs from the original-Plus hardware input')
        cartridges.append(cpr)

    def run(job):
        page, contend = job
        prefix = args.out / (f'{page:02d}' + ('-contend' if contend else ''))
        subprocess.run([str(binary), str(cartridges[page]), str(prefix), '400', '--overlap',
                        *(['--contend'] if contend else [])], check=True)
        return check(Path(f'{prefix}-overlap-results.json'), page, ' contend' if contend else '')

    jobs = [(0, False), (1, False), (0, True)]
    with ThreadPoolExecutor(max_workers=len(jobs)) as pool:
        failures = sum(pool.map(run, jobs))
    total = 2 * len(PAGE1) + len(PAGE2)
    print(f'pa8-dma-aperture: {total - failures} passed, {failures} failed', flush=True)
    return int(failures != 0)


if __name__ == '__main__':
    sys.exit(main())
