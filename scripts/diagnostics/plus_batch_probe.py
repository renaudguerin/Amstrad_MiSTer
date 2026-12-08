#!/usr/bin/env python3
"""Build and decode the 9-page CPC 6128 Plus probe batch (2026-12-07)."""
import argparse
import hashlib
import shutil
import struct
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))
import pri_alias_probe  # noqa: E402
from plus_hw_probes import EXTRA_GLYPHS, font, text  # noqa: E402

CPR_SHA256 = '12fb67a72caaec52ec7e50718a180bbfd337cc16a7cbe9e814914f9c4996efec'
START_PAGE_OFFSET = 190
PAGE_COUNT = 9
REPS = 8

NOP = 0x4000
INT = 0x4010
STOP = 0x4020
INT_STOP = 0x4030
LOOP = 0x4001
PAUSE0 = 0x1000
REP0, REP1, REP2, REP3, REP4 = 0x2000, 0x2001, 0x2002, 0x2003, 0x2004
REP1_LOOP = 0x6001
REP3_LOOP = 0x6003

DMA_LISTS = [
    (PAUSE0, INT_STOP),
    (NOP, INT_STOP),
    (NOP, NOP, INT_STOP),
    (REP0, NOP, LOOP, INT_STOP),
    (REP1, NOP, LOOP, INT_STOP),
    (REP2, NOP, LOOP, INT_STOP),
    (REP3, NOP, LOOP, INT_STOP),
    (REP4, NOP, LOOP, INT_STOP),
    (REP3, NOP, REP1_LOOP, LOOP, INT_STOP),
    (REP3, NOP, REP3_LOOP, INT_STOP),
    (NOP, REP1_LOOP, INT_STOP),
]

FOOTER = 'ANY KEY OR FIRE: NEXT PAGE   (P1-P9 WRAP)'


def p1_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P1/9  VBLANK RELEASE: 02EF BURST & 64US LINE'),
        (1, 2, 'BAND 1 (TOP): 02EF 2US BURST (4X). ONSET AT C0=25 (C0=26 FOR M4)'),
        (2, 2, '  EXTRA GREEN BAR AT C0=13 = M1(ACCC)   BLANKED AT C0=13 = M0/M5/M4'),
        (3, 2, 'BAND 2 (MID): 25X2US + 12US GAP + 26TH HS (4X), HS-ONLY REF BAR BELOW'),
        (4, 2, '  FLUSH RIGHT EDGE AT C0=36 = M0/M1   STEPPED 1 CHAR RIGHT = M5/M4'),
        (5, 0, '00      04      08      12      16      20      24      28      32      36'),
        (6, 0, '|   |   |   |   |   |   |   |   |   |   |   |   |   |   |   |   |   |   |   |'),
    ]


def p2_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P2/9  PHX COINCIDENCE (ACCC 16.2.2 P.166)'),
        (1, 2, 'R0=63 R3H=8. 8US TICKS FROM PRI=238 TO 52-LINE POST-RESYNC IRQ (8 REPS)'),
        (3, 2, 'CASE              TICKS  LINES  DF     PREDICTION (1 LINE = 08 TICKS)'),
        (5, 2, 'R2=50 R3L=12 (8C)                      LATE  (BOTH MODELS)'),
        (6, 2, 'R2=50 R3L=13 (8D)                      LATE  (BOTH MODELS)'),
        (7, 2, 'R2=50 R3L=14 (8E)                      EARLY -08=DELAYED GA  LATE=RAW'),
        (8, 2, 'R2=50 R3L=15 (8F)                      EARLY (BOTH MODELS)'),
        (10, 2, 'R2=51 R3L=11 (8B)                      LATE  (BOTH MODELS)'),
        (11, 2, 'R2=51 R3L=12 (8C)                      LATE  (BOTH MODELS)'),
        (12, 2, 'R2=51 R3L=13 (8D)                      EARLY -08=DELAYED GA  LATE=RAW'),
        (13, 2, 'R2=51 R3L=14 (8E)                      EARLY (BOTH MODELS)'),
        (16, 2, 'R2=50: D(8D)-D(8E) = +08 TICKS (+1 LINE) CONFIRMS CRTC3/4 +1US GA-HS'),
        (17, 2, 'R2=51: D(8C)-D(8D) = +08 TICKS (+1 LINE) CONFIRMS R2+R3L == R0+1 RULE'),
        (24, 2, FOOTER),
    ]


def p3_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P3/9  ODD <26-LINE VSYNC RETRIGGER (HCNT BIT0)'),
        (1, 2, 'VS1(R3H=4) THEN VS2 AFTER N LINES. 8US TICKS VS2->52-LINE IRQ (8 REPS)'),
        (3, 2, 'CASE                 TICKS  LINES  DF   UNIFIED  FULL-RST  RAW-WORKARND'),
        (5, 2, 'R2=50 R3L=14 ODD  7                     52L      53L       54L'),
        (6, 2, 'R2=50 R3L=14 EVEN 8                     53L      53L       53L'),
        (7, 2, 'R2=50 R3L=14 PARK28                     53L      53L       53L'),
        (9, 2, 'R2=50 R3L=13 ODD  7                     53L      54L       53L'),
        (10, 2, 'R2=50 R3L=13 EVEN 8                     54L      54L       54L'),
        (11, 2, 'R2=50 R3L=13 PARK28                     54L      54L       54L'),
        (14, 2, 'KEY DELTA (EVEN8 - ODD7) ON R3L=14:'),
        (15, 2, '  +08 TICKS (+1 LINE) = HCNT[0] PRESERVED (CURRENT UNIFIED RTL)'),
        (16, 2, '   00 TICKS ( 0 LINE) = FULL 5-BIT V26=0 RESET ON VSYNC RISE'),
        (17, 2, '  -08 TICKS (-1 LINE) = PRE-UNIFICATION RAW-HSYNC WORKAROUND'),
        (24, 2, FOOTER),
    ]


def p4_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P4/9  SHORT R3H GATING: R52 RESYNC TABLE'),
        (1, 2, 'INTCNT CLEARED AT L196 (44L BEFORE VS). 8US TICKS FROM L239 TO IRQ'),
        (3, 2, 'CASE                  TICKS  DF    UNGATED=RESYNC(~18)  GATED=WRAP(~48)'),
        (5, 2, 'R2=40 R3L=13 R3H=1                 TESTS IF LIVE VSYNC GATES INTCNTCLR'),
        (6, 2, 'R2=40 R3L=13 R3H=2                 VSYNC STILL HIGH AT V26=2 -> RESYNC'),
        (7, 2, 'R2=40 R3L=13 R3H=3                 CONTROL -> RESYNC'),
        (8, 2, 'R2=40 R3L=13 R3H=4                 CONTROL -> RESYNC'),
        (9, 2, 'R2=40 R3L=13 R3H=8                 CONTROL -> RESYNC'),
        (11, 2, 'R2=46 R3L=14 R3H=1                 STANDARD R2/R3L WITH R3H=1'),
        (12, 2, 'R2=46 R3L=14 R3H=2                 STANDARD R2/R3L WITH R3H=2'),
        (13, 2, 'R2=46 R3L=14 R3H=8                 STANDARD R2/R3L WITH R3H=8 (CTRL)'),
        (16, 2, 'NEXT TWO PAGES TEST MONITOR C-VSYNC PIN GATING DIRECTLY ON THE CRT:'),
        (17, 2, '  P5: R3H=1 R2=40 R3L=13  (0US IF GATED -> ROLLS, 256US -> STEADY)'),
        (18, 2, '  P6: R3H=2 R2=40 R3L=15  (8US IF GATED -> ROLLS, 256US -> STEADY)'),
        (24, 2, FOOTER),
    ]


def p5_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P5/9  LIVE CRT LOCK: R3H=1 R2=40 R3L=13'),
        (2, 2, 'CRTC R0=63 R1=40 R2=40 R3=0x1D (R3H=1, R3L=13) R4=38 R7=30 R9=7'),
        (5, 2, '  ACCC 16.2.2 P.165 (GATED C-VSYNC):   0 US C-VSYNC -> SCREEN ROLLS'),
        (7, 2, '  CURRENT RTL (UNGATED C-VSYNC):     256 US C-VSYNC -> ROCK STEADY'),
        (11, 2, '===================================================================='),
        (12, 2, '   P5/9   R3H = 1   R2 = 40   R3L = 13   (R3 = 1D HEX)              '),
        (13, 2, '===================================================================='),
        (17, 2, 'NOTE IF PICTURE ROLLS VERTICALLY OR HOLDS STEADY, THEN PRESS ANY KEY'),
        (24, 2, FOOTER),
    ]


def p6_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P6/9  LIVE CRT LOCK: R3H=2 R2=40 R3L=15'),
        (2, 2, 'CRTC R0=63 R1=40 R2=40 R3=0x2F (R3H=2, R3L=15) R4=38 R7=30 R9=7'),
        (5, 2, '  ACCC 16.2.2 P.165 (GATED C-VSYNC):   8 US C-VSYNC -> SCREEN ROLLS'),
        (7, 2, '  CURRENT RTL (UNGATED C-VSYNC):     256 US C-VSYNC -> ROCK STEADY'),
        (11, 2, '===================================================================='),
        (12, 2, '   P6/9   R3H = 2   R2 = 40   R3L = 15   (R3 = 2F HEX)              '),
        (13, 2, '===================================================================='),
        (17, 2, 'NOTE IF PICTURE ROLLS VERTICALLY OR HOLDS STEADY, THEN PRESS ANY KEY'),
        (24, 2, FOOTER),
    ]


def p7_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P7/9  B20-5: DCSR COLD-POR BIT7 & BIT3 (C8)'),
        (2, 2, 'PART 1 - COLD RESET DCSR (CAPTURED AT BOOT BEFORE LDIR / FIRST 52L):'),
        (3, 2, '  COLD0 (~3L PRE-52)      COLD1 (POST-PRI)      COLD2 (POST-52)'),
        (5, 2, '  POR=1 -> 80 80 80       CLASSIC-SET-ON-FIRE -> 00 00 80'),
        (7, 2, 'PART 2 - DCSR BIT 3 (C8 VS C0) AT DMA STOP (8 REPS, R1=FIRST R2=REREAD):'),
        (8, 2, 'CASE                                     R1 R2 POST DF  NOTE'),
        (10, 2, 'B20PAUSE (PPR0=00)     LD A,(6C0F)                      PREV=6C(B3=1)'),
        (11, 2, 'B20PPR   (PPR0=0F)     LD A,(6C0F)                      PREV=6C(B3=1)'),
        (12, 2, 'B20PAUSE (PPR0=00)     LD A,(HL)                        PREV=7E(B3=1)'),
        (13, 2, 'B20PAUSE (PPR0=00)     LD A,(IX+0)                      PREV=00(B3=0)'),
        (14, 2, 'B20PAUSE (PPR0=00)     LD A,(IX+8)                      PREV=08(B3=1)'),
        (15, 2, 'B20PAUSE VRAM=00       LD A,(IX+0)                      VRAM=00'),
        (16, 2, 'B20PAUSE VRAM=FF       LD A,(IX+0)                      VRAM=FF'),
        (17, 2, 'B20PAUSE IDLE (NO DMA) LD A,(6C0F)                      NO DMA CTRL'),
        (20, 2, 'BIT3=1 ONLY ON 6C/7E/08 -> CPU BUS FLOAT; ONLY ON VRAM=FF -> VID BUS;'),
        (21, 2, 'BIT3=1 ON ALL PAUSE/PPR R1 ONLY -> TRANSIENT; R1&R2 -> LATCHED STATUS.'),
        (24, 2, FOOTER),
    ]


def p8_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P8/9  B20-7: DMA REPEAT N=0..4 & REPEAT|LOOP'),
        (1, 2, 'DMA0 PPR=0 ENABLED ON L8. LN = STOP LINE - BASE (HEX), FFFF=TIMEOUT'),
        (3, 2, 'LIST                                   LN    DCSR DF  RTL   ALT'),
        (5, 2, '01 BASE: NOP, NOP, INT|STOP                           00    00'),
        (6, 2, '02 REP0: REPEAT 0, NOP, LOOP, INT|STP                 01    01'),
        (7, 2, '03 REP1: REPEAT 1, NOP, LOOP, INT|STP                 01    01'),
        (8, 2, '04 REP2: REPEAT 2, NOP, LOOP, INT|STP                 03    05(N)'),
        (9, 2, '05 REP3: REPEAT 3, NOP, LOOP, INT|STP                 05    07(N)'),
        (10, 2, '06 REP4: REPEAT 4, NOP, LOOP, INT|STP                 07    09(N)'),
        (12, 2, '07 CMB1: REP3, NOP, 6001, LOOP, I|S                   08    02(R>L)'),
        (13, 2, '08 CMB2: REP3, NOP, 6003, INT|STOP                    01    03/FF'),
        (14, 2, '09 CMB3: NOP, 6001, INT|STOP                          00    00'),
        (17, 2, '6001 = REPEAT 1|LOOP, 6003 = REPEAT 3|LOOP.'),
        (18, 2, 'RTL TREATS REPEAT|LOOP AS RESERVED NO-OP (CMB1=08, CMB2=01).'),
        (19, 2, 'REP>LOOP GIVES CMB1=02; LOOP>REP GIVES CMB2=03 OR FFFF.'),
        (24, 2, FOOTER),
    ]


def p9_text():
    return [
        (0, 2, 'PLUS BATCH 2026-12-07  P9/9  MIXED-BYTE MODE SPLIT: 0->2 & 2->0'),
        (1, 2, 'TOP 8 BANDS: MODE 0->2 AT C0=20   BOT 8 BANDS: MODE 2->0 AT C0=20'),
        (2, 2, 'BANDS TOP->BOT: 80,40,20,10,08,04,02,01 (R3L=2 HS). PEN1=Y 2=C 4=R 8=G'),
        (3, 2, 'ANY KEY OR FIRE: NEXT PAGE (WRAPS TO P1)   CLOSE-UP OF C0=20 SEAM'),
    ]


def generate(start):
    page_texts = [p1_text(), p2_text(), p3_text(), p4_text(), p5_text(),
                  p6_text(), p7_text(), p8_text(), p9_text()]
    lines = [
        f'START_PAGE equ {start}',
        f'PAGE_COUNT equ {PAGE_COUNT}',
        f'REPS       equ {REPS}',
        'page_text_table: dw ' + ','.join(f'page_{i}_text' for i in range(PAGE_COUNT)),
    ]
    for i, entries in enumerate(page_texts):
        lines += [f'page_{i}_text:', *text(entries), '    db 0xFF']

    p2_cases = [
        (50, 0x8C, 5), (50, 0x8D, 6), (50, 0x8E, 7), (50, 0x8F, 8),
        (51, 0x8B, 10), (51, 0x8C, 11), (51, 0x8D, 12), (51, 0x8E, 13),
    ]
    lines += [f'P2_COUNT equ {len(p2_cases)}', 'p2_cases:']
    for r2, r3, row in p2_cases:
        lines.append(f'    db {r2}, 0x{r3:02X} : dw 0x{0xC000 + row * 80 + 20:04X}')

    p3_cases = [
        (0x4E, 7, 5), (0x4E, 8, 6), (0x4E, 28, 7),
        (0x4D, 7, 9), (0x4D, 8, 10), (0x4D, 28, 11),
    ]
    lines += [f'P3_COUNT equ {len(p3_cases)}', 'p3_cases:']
    for r3, gap, row in p3_cases:
        lines.append(f'    db 0x{r3:02X}, {gap} : dw 0x{0xC000 + row * 80 + 23:04X}')

    p4_cases = [
        (40, 0x1D, 5), (40, 0x2D, 6), (40, 0x3D, 7), (40, 0x4D, 8), (40, 0x8D, 9),
        (46, 0x1E, 11), (46, 0x2E, 12), (46, 0x8E, 13),
    ]
    lines += [f'P4_COUNT equ {len(p4_cases)}', 'p4_cases:']
    for r2, r3, row in p4_cases:
        lines.append(f'    db {r2}, 0x{r3:02X} : dw 0x{0xC000 + row * 80 + 24:04X}')

    p7_cases = [
        (0, 0x00, 0, 0x00, 10),
        (1, 0x0F, 0, 0x00, 11),
        (0, 0x00, 1, 0x00, 12),
        (0, 0x00, 2, 0x00, 13),
        (0, 0x00, 3, 0x00, 14),
        (0, 0x00, 2, 0x00, 15),
        (0, 0x00, 2, 0xFF, 16),
        (0, 0x00, 4, 0x00, 17),
    ]
    lines += [f'P7_COUNT equ {len(p7_cases)}', 'p7_cases:']
    for lidx, ppr, rmode, vfill, row in p7_cases:
        lines.append(f'    dw 0x{0x1000 + lidx * 16:04X} : db 0x{ppr:02X}, {rmode}, 0x{vfill:02X} : dw 0x{0xC000 + row * 80 + 43:04X}')

    p8_cases = [
        (2, 5), (3, 6), (4, 7), (5, 8), (6, 9), (7, 10),
        (8, 12), (9, 13), (10, 14),
    ]
    lines += [f'P8_COUNT equ {len(p8_cases)}', 'p8_cases:']
    for lidx, row in p8_cases:
        lines.append(f'    dw 0x{0x1000 + lidx * 16:04X}, 0x{0xC000 + row * 80 + 41:04X}')

    lines += ['dma_lists:']
    for words in DMA_LISTS:
        assert len(words) < 8
        padded = list(words) + [STOP] * (8 - len(words))
        lines.append('    dw ' + ','.join(f'0x{w:04X}' for w in padded))
    lines += [
        'dma_lists_end:',
        'running_text:', *text([(23, 2, 'MEASURING - PLEASE WAIT...')]), '    db 0xFF',
        'done_text:', *text([(23, 2, 'DONE - PHOTOGRAPH THIS PAGE. ANY KEY OR FIRE: NEXT PAGE.')]), '    db 0xFF',
        'unlock_seq: db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE',
        'pal_m2: db 0x00,0x00, 0xFF,0x0F, 0x08,0x00',
        'pal_p9: db '
        '0x00,0x00, 0xF0,0x0F, 0x0F,0x0F, 0xFF,0x00, '
        '0xF0,0x00, 0x00,0x0F, 0x0F,0x00, 0xFF,0x0F, '
        '0x00,0x0F, 0xF0,0x08, 0x08,0x0F, 0x8F,0x00, '
        '0x80,0x08, 0x08,0x08, 0x88,0x08, 0xFF,0x0F',
        'crtc_std: db 0,63, 1,40, 2,46, 3,0x8E, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF',
        'font:', *font(),
    ]
    return '\n'.join(lines) + '\n'


def _reverse_font():
    glyphs = dict(pri_alias_probe.FONT, **EXTRA_GLYPHS)
    rev = {b'\x00' * 8: ' '}
    for ch, raw in glyphs.items():
        if ch == ' ':
            continue
        pat = bytes([*(int(r, 2) << 2 for r in raw.split()), 0])
        assert pat not in rev, f'duplicate glyph bitmap for {ch!r}'
        rev[pat] = ch
    return rev


REVERSE_FONT = _reverse_font()


def decode_vram_text(vram: bytes, row: int, col: int, width: int) -> str:
    """Decode printable ASCII characters from a Mode 2 16 KiB VRAM dump."""
    assert len(vram) == 0x4000
    out = []
    for i in range(width):
        base = row * 80 + col + i
        pat = bytes(vram[base + k * 0x800] for k in range(8))
        if pat not in REVERSE_FONT:
            raise ValueError(f'unknown glyph at row={row} col={col + i}: {pat.hex()}')
        out.append(REVERSE_FONT[pat])
    return ''.join(out)


def build(out_dir: Path, start: int = 0) -> Path:
    out_dir = Path(out_dir).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = 'plus_batch' if start == 0 else f'plus_batch_start{start:02d}'
    (out_dir / 'plus_batch.inc').write_text(generate(start))
    sjasm = shutil.which('sjasmplus') or '/opt/homebrew/bin/sjasmplus'
    raw = out_dir / f'{stem}.bin'
    subprocess.run([
        sjasm, '--nologo', '--msg=war', f'--inc={out_dir}', f'--raw={raw}',
        str(HERE / 'plus_batch_probe.asm'),
    ], check=True)
    code = raw.read_bytes()
    assert len(code) <= 0x3000
    bank = code.ljust(0x4000, b'\0')
    payload = b'AMS!cb00' + struct.pack('<I', len(bank)) + bank
    data = b'RIFF' + struct.pack('<I', len(payload)) + payload
    cpr = out_dir / f'{stem}.cpr'
    cpr.write_bytes(data)
    return cpr


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--out', type=Path, default=HERE.parents[1] / 'output_files/plus-batch-hardware')
    ap.add_argument('--start', type=int, default=0, choices=range(PAGE_COUNT))
    args = ap.parse_args()
    print(build(args.out, args.start))
