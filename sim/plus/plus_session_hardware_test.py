#!/usr/bin/env python3
"""Replay the 19 Dec 2026 6128 Plus timing session on production T80."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
from plus_batch_probe import REVERSE_FONT, decode_vram_text
from plus_hw_probes_sim import build_model
from plus_session_probe import build

# Kit standalones. See plus_session_probe for WALK and cold entry conditions.
CPR_SHA256 = {
    'P6': '6737d68c63b7bf05bd19b8ce185d68ca3b345b260d1cbe4ac62c0e54f38e67f1',
    'P8': 'ce2ea6beaa42a41830ccf3855f1ce22bc8cb30a5f5df61c0037066c6ec929dc9',
    'P2': '59d62731bacd167e9e3e2b0a49778bb47f8b3b06ce1c71fe6b0993a579a5c65c',
    'P4': 'ac6aa9501d95f7796e77a0fd2e562bfd872e30d56ba9da6c19660676808c6b4b',
    'P5': 'd3088784a4306c6a6e4603230ec2c88fde1a1b0114bf90fcd7cab0af3069b48e',
    'P4TAG': '4f6fce1f52c91dbd6a0e10110393d4dabfdcf66eb1c403ddf384677c11bb00bc',
    'P3ZERO': '7adfa8444cedf53b5b40cb557aeff0c99f87990cabcc8b6f7543a4d9a8134f15',
    'P3ADJ': '25e7985ed3e214d05a94077a91b2e66f01a667cb8009ba25e3dfe234a2f8bb28',
    'P3WIDE': '63e52a92baa818b56e84b77093a1bebe57686b53840623a4afeaaed5195c869d',
}

# HARDWARE VERIFIED 6128 Plus, WALK pages 2–8, 19 Dec 2026.
# IMG_4504.HEIC: CONTROL, MASK, D4 -6 through +2, then +3 and +4.
# [ASIC-R0-TERMINAL] IMG_4509.HEIC: R0=0,1,2 at -2,-1,0,+1 then three OUT controls.
# Both runs show the same IRQ count/tick or early VS/late VS/STATUS1.
# IMG_4511.HEIC: LN, DCSR and DF for R2/R3/R4 then 6003, R2 then
# 6005/6009 and plain R3 on each channel.
# IMG_4512.HEIC (WALK) and IMG_4539.HEIC (standalone P6).
# HS15/16/17 count and first 9 us tick over 480 iterations, then VS
# 0/1/4/7 PPI samples on lines 7, 8 and 10. Both columns agree.
TABLES = {
    'P6': ['01 00C2', '00 FFFF', '01 0079', '01 0000'] + ['01 0101'] * 3,
    'P2': ['01 0001'] * 11 + ['00 FFFF'] * 2,
    'P4': (['00 00FE'] * 4 + ['00 00FE'] * 3 + ['01 00FE']
           + ['00 00FE'] * 2 + ['01 01FE'] * 2 + ['00 01FC'] * 3),
    'P5': [f'{ln}  {dcsr}   00' for dcsr in ('C0', 'A0', '90')
           for ln in ('0006', '0006', '0006', '000A', '0012', '0006')],
}

# IMG_4505/4506/4507.MOV: R5/R1=0/40, 8/40, 0/63. Last NEW is 0
# on both scales. The marker is drawn at the same byte on all three pages.
SPLIT = {first + 3*i: (f'{reg} {i-4:+d}', 'NEW' if i <= 4 else late)
         for first, reg, late in ((9, 'SSA', 'OLD'), (39, 'SPLT', 'BASE'))
         for i in range(7)}
# [ASIC-R0-TERMINAL] IMG_4510.MOV: stripe below the split in the upper block
# during red flashes. One-based frame 49 shows R0=0 at phase -2.
TAG = {f'R0 {r0} PHASE {phase:+d}': side
       for r0, sides in enumerate(('LLLL', 'LLLR', 'LLRR'))
       for phase, side in enumerate(sides, -2)}


def check_table(name, vram):
    if not decode_vram_text(vram, 23, 0, 12).strip().startswith('DONE'):
        raise ValueError(f'{name}: missing DONE')
    columns = (32,) if name == 'P5' else (22, 47)
    for row, expected in enumerate(TABLES[name], 3):
        for col in columns:
            actual = decode_vram_text(vram, row, col, len(expected))
            if actual != expected:
                label = decode_vram_text(vram, row, 0, columns[0]).strip()
                raise ValueError(f'{name} {label} col {col}: expected {expected}, got {actual}')


def caption(frame, row, col, width):
    # Mode 2 at the motherboard's Full RGB output. The first byte starts at dot 17.
    def glyph(x):
        return bytes(sum((frame[1024*y + x + i] == 0xfff) << (7-i) for i in range(8))
                     for y in range(row*8, row*8+8))
    return ''.join(REVERSE_FONT[glyph(17 + 8*j)] for j in range(col, col+width)).strip()


def check_video(name, data, lines):
    tag = name == 'P4TAG'
    expected = TAG if tag else dict(SPLIT.values())
    seen = set()
    size = lines * 1024
    for start in range(0, len(data), size):
        frame = data[start:start+size]
        if tag:
            # Sample within the upper block after the left stub, away
            # from the lower copy. Only grade frames with the red border.
            line = frame[70*1024:71*1024].tolist()
            if 0xf00 not in line:
                continue
            label = caption(frame, 2, 5, 13)
            # The 64-dot stripe can shift within its half on short lines.
            actual = ''.join(side for side, x in (('L', 0), ('R', 320))
                             if line[x:x+320].count(0xfff) >= 32)
        else:
            marker = frame[26*1024:27*1024].tolist()
            if 0xfff not in marker:
                continue
            col = (marker.index(0xfff) - 17) // 8
            if col not in SPLIT or marker.count(0xfff) != 8:
                raise ValueError(f'{name} frame {start//size}: invalid marker at {col}')
            label, _ = SPLIT[col]
            actual = caption(frame, 1, 20, 4)
        if actual != expected[label]:
            raise ValueError(f'{name} {label} frame {start//size}: expected {expected[label]}, got {actual}')
        seen.add(label)
    if missing := expected.keys() - seen:
        raise ValueError(f'{name}: missing {sorted(missing)}')
    return len(seen)


def replay(binary, out, name):
    cart = build(out, name)
    if sha256(cart.read_bytes()).hexdigest() != CPR_SHA256[name]:
        raise ValueError(f'{name}: differs from the session kit')
    prefix = out / name
    if name == 'P8':
        # HARDWARE VERIFIED 6128 Plus, RT4K snap 5, 19 Dec 2026
        # (local/dev/docs/plus/rt4k-2026-12-19.md). At the first seam of
        # band 33, olive survives before black in 0->3 and follows black
        # in 3->0. Compare pen order, not filtered RGB or shifter rate.
        subprocess.run([binary, cart, prefix, '28'], check=True)
        pixels = Path(f'{prefix}.ppm').read_bytes().split(b'\n', 3)[3]
        for y, pair in ((112, '888800000000'), (248, '000000888800')):
            x = 3 * (1024*y + 368)
            if pixels[x:x+6].hex() != pair:
                raise ValueError(f'P8 band 33 at y={y}: expected {pair}, got {pixels[x:x+6].hex()}')
        print('P8: both mode transitions OK', flush=True)
    elif name in TABLES:
        subprocess.run([binary, cart, prefix, '450', '--vram'], check=True)
        check_table(name, Path(f'{prefix}-vram.bin').read_bytes())
        print(f'{name}: {len(TABLES[name])} rows OK', flush=True)
    else:
        frames, lines = (170, 88) if name == 'P4TAG' else (145, 27)
        subprocess.run([binary, cart, prefix, str(frames), f'--rgb-lines={lines}'], check=True)
        data = memoryview(Path(f'{prefix}-rgb.bin').read_bytes()).cast('H')
        print(f'{name}: {check_video(name, data, lines)} cells OK', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--case', choices=CPR_SHA256)
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/plus-session-hardware')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/plus_session_hardware', None)
    names = [args.case] if args.case else CPR_SHA256
    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(lambda name: replay(binary, args.out, name), names))


if __name__ == '__main__':
    main()
