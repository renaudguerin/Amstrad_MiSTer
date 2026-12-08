#!/usr/bin/env python3
"""Build the 3-page RetroTINK-friendly CPC 6128 Plus follow-up probe CPR (2026-12-08).

Pages:
  P1/3 : Mixed-byte mode split 0->2 (top 8 bands) & 2->0 (bottom 8 bands)
         with R3=0x82 @ C0=20 + R3=0x8E @ C0=46 (exact 4.00us HSYNC_O every 64.00us)
  P2/3 : Mixed-byte mode split 2->1 (top 8 bands) & 1->0 (bottom 8 bands), same sync
  P3/3 : DCSR bit 3 (C8 vs C0) 64-us STOP-line sweep (t=0..63us) + DMA0 ISR tests

Requires /opt/homebrew/bin/sjasmplus (or sjasmplus on PATH).
"""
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
from plus_hw_probes import font, text  # noqa: E402

CPR_SHA256 = 'd2e2edcdd1502d99e96882deedbde1765e50191f347591804f3980ab39ba3a40'
START_PAGE_OFFSET = 143
PAGE_COUNT = 3
REPS = 4
SWEEP_REPS = 2

NOP = 0x4000
INT = 0x4010
STOP = 0x4020
INT_STOP = 0x4030
PAUSE0 = 0x1000
PAUSE3 = 0x1003

DMA_LISTS = [
    (PAUSE0, INT_STOP),      # 0: B20PAUSE (PAUSE 0, INT|STOP)
    (NOP, INT_STOP),         # 1: NOP control (NOP, INT|STOP)
    (PAUSE3, INT_STOP),      # 2: B20PPR (PAUSE 3, INT|STOP)
]

FOOTER = 'ANY KEY OR FIRE: NEXT PAGE   (P1-P3 WRAP)'

# Address helpers for split-width (R1=28) screens:
# Rows 0..3: 4*40 = 160 words (0xC000..0xC13F)
# Top 8 bands (rows 4..11): 8*28 = 224 words (0xC140..0xC2FF) -> Row 12 starts at 0xC300
# Mid row 12: 40 words (0xC300..0xC34F)
# Bot 8 bands (rows 13..20): 8*28 = 224 words (0xC350..0xC50F)
# Rows 21..24: 4*40 = 160 words -> Row 21=0xC510, Row 24=0xC600
SPLIT_MID_BASE = 0xC300
SPLIT_BOT_BASE = 0xC350
SPLIT_FOOTER_BASE = 0xC600


def text_at(base_addr: int, msg: str, inv: bool = False) -> list[str]:
    enc = ','.join(str(ord(ch)) for ch in msg)
    return [f'    db {1 if inv else 0} : dw 0x{base_addr:04X} : db {enc},0']


def p1_text():
    entries = text([
        (0, 2, 'PLUS FOLLOWUP 2026-12-08  P1/3  MIXED-BYTE 0->2 & 2->0 (RETROTINK SYNC)'),
        (1, 2, 'TOP 8 BANDS (ROWS 4..11): MODE 0->2   BOT 8 BANDS (ROWS 13..20): MODE 2->0'),
        (2, 2, 'SUBLINE1 R3=82 @ C0=20 (SWITCH)  SUBLINE2 R3=8E @ C0=46 (4US HSYNC EVERY LINE)'),
        (3, 2, 'BANDS: 80,40,20,10,08,04,02,01   1=YEL 2=CYN 4=RED 5=ORG 8=GRN 10=MNT 12=OLV'),
    ])
    entries += text_at(SPLIT_MID_BASE + 8, '--- BOTTOM HALF: MODE 2 -> MODE 0 AT C0=20 (BANDS 80..01) ---')
    entries += text_at(SPLIT_FOOTER_BASE + 2, FOOTER)
    return entries


def p2_text():
    entries = text([
        (0, 2, 'PLUS FOLLOWUP 2026-12-08  P2/3  MIXED-BYTE 2->1 & 1->0 (RETROTINK SYNC)'),
        (1, 2, 'TOP 8 BANDS (ROWS 4..11): MODE 2->1   BOT 8 BANDS (ROWS 13..20): MODE 1->0'),
        (2, 2, 'SUBLINE1 R3=82 @ C0=20 (SWITCH)  SUBLINE2 R3=8E @ C0=46 (4US HSYNC EVERY LINE)'),
        (3, 2, 'BANDS: 80,40,20,10,08,04,02,01   M1 PENS: 0=BLK 1=YEL 2=CYN 3=MAG'),
    ])
    entries += text_at(SPLIT_MID_BASE + 8, '--- BOTTOM HALF: MODE 1 -> MODE 0 AT C0=20 (BANDS 80..01) ---')
    entries += text_at(SPLIT_FOOTER_BASE + 2, FOOTER)
    return entries


def p3_text():
    rows = [
        (0, 2, 'PLUS FOLLOWUP 2026-12-08  P3/3  DCSR BIT3 (C8 VS C0) STOP-LINE SWEEP & DI POLL'),
        (1, 2, 'SEC A: B20PAUSE (PAUSE 0, INT/STP) DI SWEEP OF LD A,(6C0F) ACROSS 64US LINE'),
        (2, 2, 'CELLS = OR OF 2 REPS (ANY B3=1 STICKS). T=00..63US FROM STOP WINDOW START:'),
        (3, 14, '+0   +1   +2   +3   +4   +5   +6   +7'),
    ]
    for r in range(8):
        rows.append((4 + r, 2, f'T={r * 8:02d}..{r * 8 + 7:02d}:'))
    rows += [
        (12, 2, 'BIT3=1 HITS (SEC A): 00   FIRST T=-- VAL=--'),
        (14, 2, 'SEC B: EXACT B20PAUSE/B20PPR DI POLLING (4 REPS: OR1 OR2 POST DF)'),
        (15, 2, '01 B20PAUSE 00 PAUSE 0 (EXACT)'),
        (16, 2, '02 B20PAUSE 00 NOP     (CTRL)'),
        (17, 2, '03 B20PAUSE 00 PAUSE 0 (+2US)'),
        (18, 2, '04 B20PAUSE 00 PAUSE 0 (IX+0)'),
        (19, 2, '05 B20PPR PPR0=0F      (EXACT)'),
        (20, 2, '06 B20PPR PPR0=07      (CTRL)'),
        (24, 2, FOOTER),
    ]
    return text(rows)


def generate(start: int) -> str:
    page_texts = [p1_text(), p2_text(), p3_text()]
    lines = [
        f'START_PAGE equ {start}',
        f'PAGE_COUNT equ {PAGE_COUNT}',
        f'REPS       equ {REPS}',
        f'SWEEP_REPS equ {SWEEP_REPS}',
        f'SPLIT_BOT_BASE equ 0x{SPLIT_BOT_BASE:04X}',
        'page_text_table: dw ' + ','.join(f'page_{i}_text' for i in range(PAGE_COUNT)),
    ]
    for i, entries in enumerate(page_texts):
        lines += [f'page_{i}_text:', *entries, '    db 0xFF']

    # P3 Section A screen addresses (8x8 grid at rows 4..11, cols 14+c*5)
    lines.append('p3a_addrs:')
    for r in range(8):
        addrs = [f'0x{0xC000 + (4 + r) * 80 + 14 + c * 5:04X}' for c in range(8)]
        lines.append('    dw ' + ','.join(addrs))

    # P3 Section B cases: (list_idx, ppr, mode, screen_row)
    # mode 0: exact pause.asm, mode 1: +2us pause, mode 2: ix+0 pause, mode 3: exact ppr.asm
    p3b_cases = [
        (0, 0x00, 0, 15),
        (1, 0x00, 0, 16),
        (0, 0x00, 1, 17),
        (0, 0x00, 2, 18),
        (2, 0x0F, 3, 19),
        (2, 0x07, 3, 20),
    ]
    lines += [f'P3B_COUNT equ {len(p3b_cases)}', 'p3b_cases:']
    for lidx, ppr, rmode, row in p3b_cases:
        lines.append(f'    dw 0x{0x1000 + lidx * 16:04X} : db 0x{ppr:02X}, {rmode} : dw 0x{0xC000 + row * 80 + 40:04X}')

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
        # Distinct 16-color GRB 12-bit palette (pen 5=orange F0,07; pen 8=green 00,0F)
        'pal_p9: db '
        '0x00,0x00, 0xF0,0x0F, 0x0F,0x0F, 0xFF,0x00, '
        '0xF0,0x00, 0xF0,0x07, 0x0F,0x00, 0xFF,0x0F, '
        '0x00,0x0F, 0xF8,0x08, 0x08,0x0F, 0x8F,0x00, '
        '0x80,0x08, 0x08,0x08, 0x88,0x08, 0xF8,0x0F',
        'crtc_std: db 0,63, 1,40, 2,46, 3,0x8E, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF',
        'font:', *font(),
    ]
    return '\n'.join(lines) + '\n'


def build(out_dir: Path, start: int = 0) -> Path:
    out_dir = out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = 'plus-followup-20261208' if start == 0 else f'plus-followup-20261208-start{start:02d}'
    (out_dir / 'plus_followup.inc').write_text(generate(start))
    sjasm = shutil.which('sjasmplus') or '/opt/homebrew/bin/sjasmplus'
    raw = out_dir / f'{stem}.bin'
    subprocess.run([
        sjasm, '--nologo', '--msg=war', f'--inc={out_dir}', f'--raw={raw}',
        f'--lst={out_dir / (stem + ".lst")}', f'--sym={out_dir / (stem + ".sym")}',
        str(HERE / 'plus_followup_probe.asm'),
    ], check=True)
    code = raw.read_bytes()
    assert len(code) <= 0x3000, f'program too large: {len(code)} bytes'
    bank = code.ljust(0x4000, b'\0')
    payload = b'AMS!cb00' + struct.pack('<I', len(bank)) + bank
    data = b'RIFF' + struct.pack('<I', len(payload)) + payload
    cpr = out_dir / f'{stem}.cpr'
    cpr.write_bytes(data)
    return cpr


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--out', type=Path, default=HERE)
    ap.add_argument('--start', type=int, default=0, choices=range(PAGE_COUNT))
    ap.add_argument('--all-starts', action='store_true')
    args = ap.parse_args()
    starts = range(PAGE_COUNT) if args.all_starts else (args.start,)
    for s in starts:
        cpr = build(args.out, s)
        print(f'{cpr}: sha256={hashlib.sha256(cpr.read_bytes()).hexdigest()}', flush=True)
