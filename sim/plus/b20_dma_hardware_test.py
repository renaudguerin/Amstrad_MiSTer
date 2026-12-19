#!/usr/bin/env python3
"""Replay the photographed B20 and GXREAD cartridges on production T80."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / 'scripts/diagnostics'))
from b20_dma_probe import IMAGES, SOURCE, build
from plus_hw_probes_sim import build_model

# HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-06, B20 cartridges.
# local/captures/hardware-session-2026-12-06/plus-6128plus/:
# IMG_4395 (PPR), IMG_4396 and IMG_4397 (identical PAUSE runs),
# IMG_4398 (REPEAT), IMG_4399 (DCSR), IMG_4400 (COLLIDE).
# Every DCSR bit is exact except bit 3 in three ST cells (BIT3_EXPECTED).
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
# DCSR bit 3 is the 1 us DMA execute flag (Open-items P5/6). ST is the first
# poll that sees the channel stopped; it reads C8 only if that poll lands in
# the STOP's execute bin. In these three cells the replay's read falls in the
# other microsecond than the photographed one, although the poll counts
# match; the follow-up P3/3 DI copies of the PPR and PAUSE lists (IMG_4433
# Sec-B rows 01, 05) read C0, and moving the PAUSE poll path by 2 us flips
# row 03 between C8 and C0. Bit 3 alone is excused here; the other seven
# bits stay exact. An XPASS means the replay now reproduces the read phase
# and fails the test until the obsolete exception is removed. Every other
# ST cell, bit 3 included, is exact.
BIT3_EXPECTED = {
    ('ppr', 'PPR0 0F', 'ST'),        # hardware C8, replay C0
    ('ppr', 'RAM 07 REPEAT', 'ST'),  # hardware C0, replay C8
    ('pause', '00 PAUSE 0', 'ST'),   # hardware C8, replay C0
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


def check(name, ram, *, strict=False):
    if len(ram) != 0x200 or ram[0x30] != 0xa5:
        raise RuntimeError(f'{name}: incomplete or invalid guest RAM result')
    errors = 0
    for i, (label, columns, photo, observed) in enumerate(rows(name, ram)):
        for col, want, got in zip(columns.split(), photo, observed):
            expected = not strict and (name, label, col) in BIT3_EXPECTED
            mask = 0xF7 if expected else 0xFF
            if (got ^ want) & mask:
                errors += 1
                print(f'FAIL {name} {label} {col}: hardware={want:02X} rtl={got:02X}')
            elif expected and got == want:
                errors += 1
                print(f'XPASS {name} {label} {col}: bit 3 now matches; drop it from BIT3_EXPECTED')
        if name not in TIMING:
            continue
        got_count = int.from_bytes(observed[4:], 'big')
        want_count = int.from_bytes(photo[4:], 'big')
        # A relative check alone accepts any uniform shift, including
        # extra complete polling loops before the first sample.
        if abs(got_count - want_count) > (0 if strict else 1):
            errors += 1
            print(f'FAIL {name} {label}: polls hardware={want_count} rtl={got_count}')
        if strict:
            continue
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


# HARDWARE VERIFIED GXREAD.CPR, 19 Dec 2026. Both machines return the
# instruction bytes on undriven reads and 80/C1/F7 at all 16 DCSR aliases.
# local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4513.HEIC
# local/captures/hardware-session-2026-12-19/gx4000/phone/
# Both GX4000 starts read 80 after ASIC unlock. A DMA ACK clears bit 7
# before each raster trial. Only the ADC7 frame samples differ.
GX4000_ADC7 = {
    'IMG_4549.jpg': bytes.fromhex('01 00 00 00 00 00 00 00'),  # C4CPC menu
    'IMG_4550.jpg': bytes.fromhex('00 00 01 00 00 01 00 00'),  # direct boot
}


def gxread(binary, work, *, gx4000, strict):
    work.mkdir(parents=True, exist_ok=True)
    image = work / 'GXREAD.CPR'
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', f'--inc={SOURCE}',
                    f'--raw={image}', SOURCE / 'gxread.asm'], check=True)
    if sha256(image.read_bytes()).hexdigest() != 'd485a48f851b956d24620bb3d7191747450d86e6ddc711cd6bff4ceab14d56de':
        raise ValueError('GXREAD differs from the photographed cartridge')
    flags = ['--gx4000'] if gx4000 else []
    subprocess.run([binary, image, work / 'gxread', '35', '--b20', *flags], check=True)
    ram = (work / 'gxread-b20-results.bin').read_bytes()
    return check_gxread(ram, gx4000=gx4000, strict=strict)


def check_gxread(ram, *, gx4000, strict):
    model = 'GX4000' if gx4000 else '6128 Plus'
    if len(ram) != 0x200 or ram[0x30] != 0xa5:
        raise RuntimeError(f'GXREAD {model} did not finish')
    # Offsets in the results page at &8100. A pending raster under DI
    # leaves bit 7 low after DMA ACK until the raster is acknowledged.
    ack = bytes.fromhex('C0 04 00 EE 00 06 80')
    rows = {
        0x00: bytes.fromhex('80 06'),
        0x50: bytes.fromhex('3F 3F 3F 3F 3F 00 3F 00'),
        0x70: bytes([0x80]) * 16,
        0x80: bytes([0xC1]) * 16,
        0x90: bytes([0xF7]) * 16,
        0xA0: ack, 0xB0: ack,
    }
    for base in (0x10, 0xC0):  # RAM and ROM instruction streams
        rows[base] = bytes.fromhex('50 68 7E 7E A5 5A 0B 5A')
        rows[base + 0x10] = bytes.fromhex('00 5A')
        rows[base + 0x20] = bytes([0xB0]) * 8
        rows[base + 0x30] = bytes([0x1A]) * 6
    errors = 0
    for offset, expected in rows.items():
        actual = ram[0x100 + offset:0x100 + offset + len(expected)]
        if actual != expected:
            print(f'FAIL GXREAD {model} 81{offset:02X} hardware={expected.hex(" ")} rtl={actual.hex(" ")}')
            errors += 1
    # MODEL LIMIT: the disconnected GX4000 varied by one count. Compare
    # both traces literally, allowing only the fixed 00 model in normal
    # mode. The later ADC0-7 sweep at 8150 stays exact on both machines.
    samples = ram[0x160:0x168]
    traces = GX4000_ADC7 if gx4000 else {'IMG_4513.HEIC': bytes(8)}
    for photo, trace in traces.items():
        for i, (want, got) in enumerate(zip(trace, samples)):
            if want == got:
                continue
            known = not strict and gx4000 and want == 1 and got == 0
            status = 'XFAIL' if known else 'FAIL'
            print(f'{status} GXREAD {model} {photo} ADC7 {0x8160+i:04X}: hardware={want:02X} rtl={got:02X}')
            if not known:
                errors += 1
    print(f'GXREAD {model}: {errors} failures', flush=True)
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    cases = (*IMAGES, 'gxread', 'gxread-gx4000')
    parser.add_argument('--case', choices=cases, nargs='+', default=cases)
    parser.add_argument('--strict', action='store_true',
                        help='compare all photographed values literally, including STOP timing and ADC7')
    parser.add_argument('--binary', type=Path)
    parser.add_argument('--out', type=Path, default=ROOT / 'output_files/b20-dma-hardware')
    args = parser.parse_args()
    binary = args.binary or build_model(ROOT / 'sim/plus/obj_dir/b20_dma_hardware', None)

    def run(name):
        work = args.out / name
        if name in ('gxread', 'gxread-gx4000'):
            return gxread(binary, work, gx4000=name == 'gxread-gx4000', strict=args.strict)
        cpr = build(work, name)
        prefix = work / name
        subprocess.run([str(binary), str(cpr), str(prefix), '120', '--b20'], check=True)
        return check(name, Path(f'{prefix}-b20-results.bin').read_bytes(), strict=args.strict)

    with ThreadPoolExecutor(max_workers=4) as pool:
        return bool(sum(pool.map(run, args.case)))


if __name__ == '__main__':
    sys.exit(main())
