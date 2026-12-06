#!/usr/bin/env python3
"""Build the PA8 DMA enable-aperture and IC116 split-ack diagnostic CPR (sjasmplus).

Self-labelled 2-screen Amstrad Plus/GX4000 diagnostic cartridge readable from
ordinary photographs of the screen:
  Page 1 (index 0): DMA enable aperture sweep around HSYNC/dead-cycle boundary
                    (R0=63, R2=51, R3=0x8C, R9=7, R5=0; DCSR=&06 at C50..C54,
                    early-enable steady controls, DMA1/DMA2/PAUSE controls).
  Page 2 (index 1): IC116 acknowledge split for Sonic's EI; LD A,&97; LD (&B803),A
                    sequence at A13=0 (&982E) and A13=1 (&A82E) swept +-2 chars
                    around L255/C63->L256/C0, plus B20 write/HALT/NOP controls.
"""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import struct
import subprocess
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from plus_hw_probes import font, text

VERSION = 'V2'

# Calibrated in production-T80 simulation (plus_hw_probes_sim) against PRI=2 sync
# (Page 0) and PRI=250 sync (Page 1). Placeholder values are refined once simulated.
DEFAULT_P0_WRITE_BASE = 460   # TIMING_A offset where LD (&6C0F),A lands on L10/C52
DEFAULT_P0_EARLY_OFF = 438    # TIMING_A offset where early LD (&6C0F),A lands on L10/C30
DEFAULT_P1_COARSE = 20        # DJNZ loop count (x3) under DI from PRI=250 to L255
DEFAULT_P1_SLED_BASE = 33     # NOPs before 982E/A82E so ACK spans L255/C63->L256/C0

# Page 0 rows: (label, kind, disp_from_c52, dcsr_val, flags)
# flags: bit 0 = PRI=10 reference (write dummy RAM, POST_PRI=10)
#        bit 1 = use PAUSE 1; INT|STOP list at 0x1010 (else INT|STOP at 0x1000)
#        bit 2 = early enable (use P0_EARLY_OFF instead of P0_WRITE_BASE + disp)
P0_ROWS = [
    ('PRI=10 REF',     0, 0x00, 0x05),  # early dummy write, PRI=10
    ('EARLY DMA1',     0, 0x02, 0x04),
    ('EARLY DMA2',     0, 0x04, 0x04),
    ('EARLY BOTH',     0, 0x06, 0x04),
    ('EARLY PAUSE',    0, 0x06, 0x06),
    ('BOTH  C50 -2',  -2, 0x06, 0x00),
    ('BOTH  C51 -1',  -1, 0x06, 0x00),
    ('BOTH  C52  0',   0, 0x06, 0x00),
    ('BOTH  C53 +1',   1, 0x06, 0x00),
    ('BOTH  C54 +2',   2, 0x06, 0x00),
    ('DMA1  C51 -1',  -1, 0x02, 0x00),
    ('DMA1  C52  0',   0, 0x02, 0x00),
    ('DMA1  C53 +1',   1, 0x02, 0x00),
    ('DMA2  C51 -1',  -1, 0x04, 0x00),
    ('DMA2  C52  0',   0, 0x04, 0x00),
    ('DMA2  C53 +1',   1, 0x04, 0x00),
    ('PAUSE C51 -1',  -1, 0x06, 0x02),
    ('PAUSE C52  0',   0, 0x06, 0x02),
    ('PAUSE C53 +1',   1, 0x06, 0x02),
]

# Page 1 rows: (label, screen_row, disp, kind, a13)
# kind: 0=SONIC (EI;LD A,&97;LD (&B803),A), 1=WR(DE), 2=HALT, 3=NOP
P1_ROWS = [
    ('SONIC A13=0 -2',  4, -2, 0, 0),
    ('SONIC A13=0 -1',  5, -1, 0, 0),
    ('SONIC A13=0  0',  6,  0, 0, 0),
    ('SONIC A13=0 +1',  7,  1, 0, 0),
    ('SONIC A13=0 +2',  8,  2, 0, 0),
    ('SONIC A13=1 -2', 10, -2, 0, 1),
    ('SONIC A13=1 -1', 11, -1, 0, 1),
    ('SONIC A13=1  0', 12,  0, 0, 1),
    ('SONIC A13=1 +1', 13,  1, 0, 1),
    ('SONIC A13=1 +2', 14,  2, 0, 1),
    ('WR(DE) A13=0',   16,  0, 1, 0),
    ('WR(DE) A13=1',   17,  0, 1, 1),
    ('HALT   A13=0',   18,  0, 2, 0),
    ('NOP    A13=0',   19,  0, 3, 0),
]

# Production RTL prediction printed on each page. V2 prints the original
# CPC 6128 Plus result of 2026-12-05, which the RTL now reproduces (regression
# sim/plus pa8-dma-aperture). Page 2 matched V1's prediction unchanged.
P0_RTL_PRED = 'RTL: JUMP C53->C54 (+0->+1); EARLY D1/D2=+3 BOTH=+4 PAUSE=+68 (L+1)'
P1_RTL_PRED = 'RTL: SONIC/WR A13=0->04(SPL); A13=1,HALT,NOP->06(RAS); DCSR=80'
# Labels of the V1 cartridge photographed on the original 6128 Plus
# (sha256 ae192bdb...9fb2d). Only these header strings differ from V2.
HARDWARE_V1_LABELS = dict(
    version='V1',
    p0_pred='RTL: JUMP C52->C53 (+0->+1); EARLY D1/D2=+3 BOTH=+4 PAUSE=+68 (L+1)',
)


def generate(start, p0_write_base, p0_early_off, p1_coarse, p1_sled_base,
             version=VERSION, p0_pred=P0_RTL_PRED):
    inc = [
        f'START_PAGE equ {start}',
        f'P0_ROWS equ {len(P0_ROWS)}',
        f'P1_ROWS equ {len(P1_ROWS)}',
        f'P1_COARSE equ {p1_coarse}',
    ]
    p0_offsets = [
        p0_early_off if (flags & 4) else (p0_write_base + disp)
        for (_, disp, _, flags) in P0_ROWS
    ]
    inc.append('p0_offset_table: dw ' + ','.join(str(x) for x in p0_offsets))
    inc.append('p0_dcsr_table: db ' + ','.join(f'0x{d:02X}' for (_, _, d, _) in P0_ROWS))
    inc.append('p0_flags_table: db ' + ','.join(f'0x{f:02X}' for (_, _, _, f) in P0_ROWS))

    p1_sleds = [p1_sled_base + disp for (_, _, disp, _, _) in P1_ROWS]
    assert all(1 <= s <= 60 for s in p1_sleds), f'p1_sleds out of range: {p1_sleds}'
    inc.append('p1_sled_table: db ' + ','.join(str(s) for s in p1_sleds))
    inc.append('p1_kind_table: db ' + ','.join(str(k) for (_, _, _, k, _) in P1_ROWS))
    inc.append('p1_a13_table: db ' + ','.join(str(a) for (_, _, _, _, a) in P1_ROWS))
    inc.append('p1_srow_table: db ' + ','.join(str(r) for (_, r, _, _, _) in P1_ROWS))

    inc.append('page_text_table: dw page_0,page_1')
    inc.append('page_0:')
    inc += text([
        (0, 2, f'PA8-A DMA ENABLE APERTURE {version}   1/2   R0=63 R2=51 R3=8C R9=7'),
        (1, 2, p0_pred),
        (2, 2, 'CASE            LN  C0   DT   N  V1 S1  V2 S2  PO  DF RP FL'),
    ])
    inc += text([(3 + i, 2, label) for i, (label, *_r) in enumerate(P0_ROWS)])
    inc += text([
        (22, 2, 'LN:L-10 C0:CHAR DT:US-PRI(DEC)  N/V/S/PO/DF/RP/FL:HEX V:00=D2 02=D1 06=PRI'),
    ])
    inc.append('    db 0xFF')

    inc.append('page_1:')
    inc += text([
        (0, 2, f'PA8-B IC116 ACK SPLIT {version}   2/2   IVR=0 I=B8 PRI=FF NO DMA'),
        (1, 2, 'EI; LD A,&97; LD (&B803),A AT 982E (A13=0) & A82E (A13=1), +-2 CHARS'),
        (2, 2, P1_RTL_PRED),
        (3, 2, 'CASE             N  VEC TAG  DCSR PC    B3I B3P PO  DF RP FL'),
    ])
    inc += text([(srow, 2, label) for (label, srow, *_r) in P1_ROWS])
    inc += text([
        (21, 2, 'ALL HEX. VEC:06=RAS (NO SPLIT) 04=SPL (IC116 SPLIT). PC=STACKED CONT.'),
        (22, 2, 'B3I/B3P=(&B803) IN ISR / AFTER RET. 8 REPS/ROW, DF=00 MEANS STABLE.'),
    ])
    inc.append('    db 0xFF')

    inc += ['progress_text:'] + text([(23, 2, 'RUNNING CASE=    REP=     PLEASE WAIT                       ')]) + ['    db 0xFF']
    inc += ['done_text:'] + text([(23, 2, 'DONE - PHOTOGRAPH THIS PAGE. ANY KEY OR FIRE: NEXT PAGE.    ')]) + ['    db 0xFF']
    inc += [
        'unlock_seq: db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE',
        'palette: db 0x00,0x00, 0xFF,0x0F, 0x08,0x00',
        'crtc_sonic: db 0,63, 1,40, 2,51, 3,0x8C, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF',
        'font:',
    ] + font()
    return '\n'.join(inc) + '\n'


def build(destination, start=0,
          p0_write_base=DEFAULT_P0_WRITE_BASE,
          p0_early_off=DEFAULT_P0_EARLY_OFF,
          p1_coarse=DEFAULT_P1_COARSE,
          p1_sled_base=DEFAULT_P1_SLED_BASE,
          stem=None, labels=None):
    if start not in (0, 1):
        raise ValueError('start must be 0 or 1')
    sjasm = shutil.which('sjasmplus')
    if not sjasm:
        raise SystemExit('sjasmplus not found on PATH')
    destination = Path(destination).resolve()
    destination.mkdir(parents=True, exist_ok=True)
    if stem is None:
        stem = 'pa8-dma-aperture' if start == 0 else f'pa8-dma-aperture-start{start:02d}'
    (destination / 'pa8_dma_aperture.inc').write_text(
        generate(start, p0_write_base, p0_early_off, p1_coarse, p1_sled_base,
                 **(labels or {})))
    raw = destination / f'{stem}.bin'
    subprocess.run([
        sjasm, '--nologo', '--msg=war',
        f'--inc={destination}',
        f'--raw={raw}',
        f'--lst={destination / (stem + ".lst")}',
        f'--sym={destination / (stem + ".sym")}',
        str(HERE / 'pa8_dma_aperture.asm'),
    ], check=True)
    code = raw.read_bytes()
    assert len(code) <= 0x1700, f'code ({len(code)} bytes) must stay below 9700'
    bank = code + bytes(0x4000 - len(code))
    payload = b'AMS!cb00' + struct.pack('<I', len(bank)) + bank
    data = b'RIFF' + struct.pack('<I', len(payload)) + payload
    cpr = destination / f'{stem}.cpr'
    cpr.write_bytes(data)
    meta = dict(
        sha256=hashlib.sha256(data).hexdigest(),
        program_bytes=len(code),
        start=start,
        p0_write_base=p0_write_base,
        p0_early_off=p0_early_off,
        p1_coarse=p1_coarse,
        p1_sled_base=p1_sled_base,
        p0_rows=[r[0] for r in P0_ROWS],
        p1_rows=[r[0] for r in P1_ROWS],
    )
    cpr.with_suffix('.json').write_text(json.dumps(meta, indent=2) + '\n')
    print(f'{cpr}: {len(code)} bytes, sha256={meta["sha256"]}', flush=True)
    return cpr


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path,
                        default=HERE.parents[1] / 'output_files/pa8-dma-aperture')
    parser.add_argument('--start', type=int, choices=(0, 1), default=0)
    parser.add_argument('--stem', type=str, default=None)
    parser.add_argument('--p0-write-base', type=int, default=DEFAULT_P0_WRITE_BASE)
    parser.add_argument('--p0-early-off', type=int, default=DEFAULT_P0_EARLY_OFF)
    parser.add_argument('--p1-coarse', type=int, default=DEFAULT_P1_COARSE)
    parser.add_argument('--p1-sled-base', type=int, default=DEFAULT_P1_SLED_BASE)
    args = parser.parse_args()
    build(args.output_dir, args.start,
          args.p0_write_base, args.p0_early_off,
          args.p1_coarse, args.p1_sled_base,
          args.stem)
