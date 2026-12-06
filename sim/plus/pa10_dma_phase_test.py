#!/usr/bin/env python3
"""Replay the photographed CPC 6128 Plus PA10 V1 cartridge on production T80."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
import pa10_dma_probe as probe
from plus_hw_probes_sim import build_model

CPR_SHA256 = '5c17a42a2c6e1539a94d7c31fa04827db7ba21cba1df644e3e0266262a08e56e'

# HARDWARE VERIFIED: CPC 6128 Plus, PA10 V1, 2026-12-06,
# local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4392–4394.
# All DF bytes are 00 over eight trials. Each row below gives one screen cell.
# Include the REF rows and controls as well as the write-phase sweeps.
REF = ['21CE 80 00', '21CE 80 00', '21CD 80 00']
REDIRECT = '41 00 00 00 00'
NEXT_LINE = '01 41 00 00 00'
SAR = [
    *REF, '01 00 00 00 00', REDIRECT, '41 41 00 00 00',
    *[REDIRECT] * (5 * 3),  # C50–C54, including IX C54 (photo correction)
    *[NEXT_LINE] * (2 * 3),
]
PPR = [
    *REF, '0008 40 00', '0010 40 00', '0003 40 00', '0000 40 00',
    *['0010 40 00'] * (6 * 3), *['0009 40 00'] * 3,  # Launch C50–C56
    *['0000 40 00'] * (3 * 3), *['0001 40 00'] * (4 * 3),  # Live C50–C56
]
ENABLE = [
    *REF,
    '22 22 00 00 00', *['32 22 00 00 00'] * 3, '04 10 00 00 00',
    '41 41 00 00 00', *['61 41 00 00 00'] * 3, '02 20 00 00 00',
    '40 00 00 00 00', '00 00 00 00 00',  # STOP ONLY and PLAIN STOP
    *['40 00 00 00 00'] * (2 * 3), *['41 40 00 00 00'] * (3 * 3),
    '01 40 00 00 00',  # PLAIN IX C55, then three INT/W1C cells
    '41 00 00 00 00', '01 00 00 00 00', '01 00 00 00 00',
]
PHOTOS = (SAR, PPR, ENABLE)

# Open discrepancies are named by cell index, in cartridge execution order.
XFAIL = (
    {18, 19, 20},              # SAR C54
    {22, 23, 31, 32, 34, 35, 36},  # PPR launch C55 and live C51/C52
    {6, 11},                   # Add at C54 (both channel pairs)
)


def check(path, page, tag):
    actual = list(probe.page_fields(path, page))
    errors = expected_failures = 0
    for index, ((trial, fields), photo) in enumerate(zip(actual, PHOTOS[page], strict=True)):
        got = ' '.join(fields)
        expected_failure = index in XFAIL[page]
        if expected_failure or got != photo:
            result = ('XPASS' if got == photo else 'XFAIL') if expected_failure else 'FAIL'
            errors += result != 'XFAIL'
            expected_failures += result == 'XFAIL'
            print(f'{result} page {page + 1}{tag} {trial.row:02}/{trial.col:02} {trial.label}: '
                  f'hardware={photo} rtl={got}', flush=True)
    print(f'PA10 page {page + 1}{tag}: {len(actual) - errors - expected_failures}/{len(actual)} '
          f'match, {expected_failures} expected differences, {errors} failures', flush=True)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--page', type=int, choices=(1, 2, 3), nargs='+', default=(1, 2, 3))
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/pa10-dma-phase')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/pa10_dma_phase', None)
    original = probe.build(args.out / '01')
    source = original.read_bytes()
    if hashlib.sha256(source).hexdigest() != CPR_SHA256:
        raise RuntimeError('cartridge differs from the photographed PA10 V1')

    images = {0: original}
    for page in (p - 1 for p in args.page if p != 1):
        cpr = probe.build(args.out / f'{page + 1:02}', page)
        if cpr.read_bytes() != source[:93] + bytes([page]) + source[94:]:
            raise RuntimeError('page selector must be the only change to the original cartridge')
        images[page] = cpr

    def run(job):
        page, contend = job
        work = args.out / f'{page + 1:02}'
        prefix = work / ('contend' if contend else 'normal')
        subprocess.run([str(binary), str(images[page]), str(prefix), '500', '--overlap', '--records=64',
                        *(['--contend'] if contend else [])], check=True)
        return check(Path(f'{prefix}-overlap-results.json'), page, ' contend' if contend else '')

    with ThreadPoolExecutor(max_workers=4) as pool:
        errors = sum(pool.map(run, [(page - 1, False) for page in args.page] +
                              ([(2, True)] if 3 in args.page and len(args.page) > 1 else [])))
    return bool(errors)


if __name__ == '__main__':
    sys.exit(main())
