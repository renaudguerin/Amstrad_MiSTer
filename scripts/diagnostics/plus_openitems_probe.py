#!/usr/bin/env python3
"""Build the 6-page CPC 6128 Plus open-items probe CPR (2026-12-08).

Every page keeps one 64 us monitor HSYNC per line and one C-VSYNC per frame,
so the RetroTINK stays locked.

Pages:
  P1/6 : Full VBLANK onset. A 1-line (R3h=1) VSYNC at C0=0 of line 112 starts
         GA VBLANK mid-frame without C-VSYNC; R1=64 keeps pixels on both sides
         of C0=0. A 24-pixel mode 1 colour code at C0=62..0 reads the onset.
  P2/6 : Mixed-byte 0->1 (top) & 1->2 (bottom)       (follow-up split kernel)
  P3/6 : Mixed-byte 1->3 (top) & 3->1 (bottom)
  P4/6 : Mixed-byte 2->3 (top) & 3->2 (bottom)
  P5/6 : DCSR bit 3 trigger sweep: 13 DMA cases x 64 one-us bins x 2 reps
  P6/6 : DMA post-taken REPEAT|LOOP context (ch0..2 + controls) and
         P8/9 REPEAT/CMB lists on channels 0..2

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

STEM = 'plus-openitems-20261208'
# The cartridge photographed on the 6128 Plus (IMG_4435..IMG_4440).
CPR_SHA256 = '0eba701b613f3ea83b85cdcde74ba559becffffcbbf2ad2f0a88af93f26348d5'
START_PAGE_OFFSET = 143
PAGE_COUNT = 6
REPS = 4          # P6 repetitions per case
SWEEP_REPS = 2    # P5 repetitions per 1 us bin
ONSET_R1_DELAY = 8   # ISR delay loop (4 us per count) before R1=64
P6_REDIR_DELAY = 11  # ISR delay loop (4 us per count) before the Section A SAR rewrite

FOOTER = 'ANY KEY OR FIRE: NEXT PAGE   (P1-P6 WRAP)'
TITLE = 'PLUS OPEN ITEMS 2026-12-08'

# --------------------------------------------------------------------------
# DMA words
NOP = 0x4000
LOOP = 0x4001
INT = 0x4010
STOP = 0x4020
INT_STOP = 0x4030
PAUSE0 = 0x1000
PAUSE1 = 0x1001
LOAD_R0_0 = 0x0000


def REPEAT(n):
    return 0x2000 | n


LIST_BASE = 0x1000
LIST_STRIDE = 16           # 8 words per list

# name -> words (padded with STOP)
LISTS = {
    # P5 (DCSR bit 3). The instruction under test is word 1 (executed on the
    # second DMA line, the swept line), except STPI (word 2, swept one line later)
    # and LOOP (word 1 is a taken LOOP).
    'REF':   [PAUSE0, INT_STOP],
    'NREF':  [NOP, INT_STOP],
    'STP':   [PAUSE0, STOP],
    'INT':   [PAUSE0, INT, NOP, NOP, STOP],
    'STPI':  [PAUSE0, INT, STOP],
    'LOAD':  [PAUSE0, LOAD_R0_0, NOP, STOP],
    'PAU1':  [PAUSE0, PAUSE1, NOP, STOP],
    'REPT':  [PAUSE0, REPEAT(2), NOP, LOOP, STOP],
    'LOOPT': [REPEAT(2), LOOP, STOP],
    'NOPC':  [PAUSE0, NOP, NOP, STOP],
    # P6 section A: post-taken combined REPEAT|LOOP context
    'CTX':   [REPEAT(2), NOP, 0x6009, INT_STOP],     # 0x6009 = REPEAT 9 | LOOP
    'CTRL':  [NOP, NOP, REPEAT(9), INT_STOP],
    'WL':    [LOOP, STOP],                          # redirect target
    # P6 section B: P8/9 lists
    'BASE':  [NOP, NOP, INT_STOP],
    'REP3':  [REPEAT(3), NOP, LOOP, INT_STOP],
    'CMB1':  [REPEAT(3), NOP, 0x6001, LOOP, INT_STOP],
    'CMB2':  [REPEAT(3), NOP, 0x6003, INT_STOP],
}


# --------------------------------------------------------------------------
# Palettes: Plus pen = (R<<4|B, G)
def pal(entries):
    out = []
    for r, g, b in entries:
        out += [(r << 4) | b, g]
    return out


# Onset page, mode 1. Pen 0 is the dark-grey field inside the band (the ISR
# switches it from black to grey on line 78 and back on line 250, so text rows
# keep a black background), pen 1 white (text), pen 2 red, pen 3 green.
PAL_ONSET = pal([(0, 0, 0), (15, 15, 15), (15, 0, 0), (0, 15, 0)] + [(0, 0, 0)] * 12)
ONSET_FIELD = pal([(5, 5, 5)])            # pen 0 inside the band
ONSET_BORDER = pal([(0, 0, 10)])          # dark blue: marks the C0=0 pixel edge at line 200
# 24 two-dot pixels over C0=62, 63, 0 (W white, R red, G green, K field grey).
# No two neighbours share a colour and every 3-pixel window is unique, so the
# last three colours before black give the blank edge to 2 dots.
ONSET_CODE = 'WRKGWGWRGRWRWGRGWKWGKWKR'
_codes = [ONSET_CODE[i:i + 3] for i in range(22)]
assert len(set(_codes)) == len(_codes)
assert all(x != y for x, y in zip(ONSET_CODE, ONSET_CODE[1:]))
PEN_OF = {'W': 1, 'R': 2, 'G': 3, 'K': 0}


def m1(pens):
    """Mode 1 byte for four pens (left pixel first): pen p -> b(3-p) high, b(7-p) low."""
    b = 0
    for p, pen in enumerate(pens):
        b |= ((pen >> 1) & 1) << (3 - p)
        b |= (pen & 1) << (7 - p)
    return b


def onset_line(ra):
    """128 bytes = 64 characters (C0 = 0..63) for raster line RA."""
    chars = [[0] * 8 for _ in range(64)]
    for i, sym in enumerate(ONSET_CODE):
        c = (62 + i // 8) % 64
        chars[c][i % 8] = PEN_OF[sym]
    for c in range(16, 20):
        chars[c] = [2 if ra % 2 == 0 else 3] * 8   # line stripes: even C9 red, odd green
    out = []
    for px in chars:
        out += [m1(px[0:4]), m1(px[4:8])]
    return out


# --------------------------------------------------------------------------
def page_text(rows):
    return text(rows)


def text_at(base_addr: int, msg: str, inv: bool = False) -> list[str]:
    enc = ','.join(str(ord(ch)) for ch in msg)
    return [f'    db {1 if inv else 0} : dw 0x{base_addr:04X} : db {enc},0']


SPLIT_MID_BASE = 0xC300
SPLIT_BOT_BASE = 0xC350
SPLIT_FOOTER_BASE = 0xC600


def onset_text():
    code = ' '.join(ONSET_CODE[i:i + 8] for i in range(0, 24, 8))
    return page_text([
        (0, 2, f'{TITLE}  P1/6  FULL VBLANK ONSET'),
        (1, 2, 'BAND: MODE 1, R1=64. A 1-LINE VSYNC (R3H=1, NO C-VSYNC) RISES AT C0=0 OF'),
        (2, 2, 'LINE 112 AND STARTS GA VBLANK MID-FRAME. SEAM CODE, 2-DOT PIXELS, C0=62 63 0:'),
        (3, 2, f'  {code}    (W=WHITE R=RED G=GREEN K=GREY FIELD)'),
        (4, 2, 'READ THE LAST 3 COLOURS BEFORE BLACK ON THE FIRST BLACK LINE (TOP OF BAND),'),
        (5, 2, 'AND ON THE LAST BAND LINE BEFORE THE BLUE BORDER (LINE 200, C0=0 REFERENCE).'),
        (6, 2, 'ALSO NOTE THE BLACK BAND HEIGHT: ABOUT 26 LINES, OR ONE LINE ONLY.'),
        (8, 2, FOOTER),
    ])


def split_text(page, top, bot, pens):
    entries = page_text([
        (0, 2, f'{TITLE}  P{page}/6  MIXED-BYTE {top} & {bot}'),
        (1, 2, f'TOP 8 BANDS (ROWS 4..11): MODE {top}   BOT 8 BANDS (ROWS 13..20): MODE {bot}'),
        (2, 2, 'SUB1 R3=82 AT C0=20 (MODE SWITCH)  SUB2 R3=8E AT C0=46 (4US HSYNC EVERY LINE)'),
        (3, 2, f'BANDS: 80,40,20,10,08,04,02,01   {pens}'),
    ])
    entries += text_at(SPLIT_MID_BASE + 8, f'--- BOTTOM HALF: MODE {bot} AT C0=20 (BANDS 80..01) ---')
    entries += text_at(SPLIT_FOOTER_BASE + 2, FOOTER)
    return entries


PENS_M0 = 'M0: 1=YEL 2=CYN 4=RED 5=ORG 8=GRN 10=MNT 12=OLV'
PENS_M13 = 'M1/M3 PENS: 0=BLK 1=YEL 2=CYN 3=MAG'

# P5 cases: (label, list, channel mask, extra lines)
P5_CASES = [
    ('CH0 P0 > INT+STOP  REF', 'REF', 1, 0),
    ('CH0 NOP> INT+STOP     ', 'NREF', 1, 0),
    ('CH0 P0 > STOP ONLY    ', 'STP', 1, 0),
    ('CH0 P0 > INT ONLY     ', 'INT', 1, 0),
    ('CH0 INT> STOP (INT ON)', 'STPI', 1, 1),
    ('CH0 P0 > LOAD R0      ', 'LOAD', 1, 0),
    ('CH0 P0 > PAUSE 1      ', 'PAU1', 1, 0),
    ('CH0 P0 > REPEAT 2     ', 'REPT', 1, 0),
    ('CH0 RP2> LOOP (TAKEN) ', 'LOOPT', 1, 0),
    ('CH0 P0 > NOP   (CTRL) ', 'NOPC', 1, 0),
    ('CH1 P0 > INT+STOP     ', 'REF', 2, 0),
    ('CH2 P0 > INT+STOP     ', 'REF', 4, 0),
    ('ALL P0 > INT+STOP     ', 'REF', 7, 0),
]
P5_FIRST_ROW = 4


def p5_text():
    rows = [
        (0, 2, f'{TITLE}  P5/6  DCSR BIT 3: TRIGGER AND WIDTH (1 US BINS)'),
        (1, 2, 'ROW = 64 READS OF 6C0F, 1 US APART, 2 REPS, ACROSS THE DMA LINE UNDER TEST'),
        (2, 2, 'B3=HITS (BIT3=1)  BINS=FIRST-LAST HIT  VAL=1ST HIT  EV=1ST CHANGED BIN'),
        (3, 5, 'CASE'), (3, 29, 'B3'), (3, 32, 'BINS'), (3, 38, 'VAL'), (3, 43, 'EV'),
        (3, 46, 'BEFORE>AFTER (BIT 3 MASKED)'),
    ]
    for i, (label, _l, _m, _x) in enumerate(P5_CASES):
        rows.append((P5_FIRST_ROW + i, 2, f'{i + 1:02d} {label}'))
    rows.append((24, 2, FOOTER))
    return page_text(rows)


# P6 cases: (label, list, channel, redirect list or None)
P6_CASES = [
    ('A CH0 CTX  RP2 NOP 6009', 'CTX', 0, 'WL'),
    ('A CH0 CTRL NOP NOP RP9 ', 'CTRL', 0, 'WL'),
    ('A CH1 CTX  RP2 NOP 6009', 'CTX', 1, 'WL'),
    ('A CH1 CTRL NOP NOP RP9 ', 'CTRL', 1, 'WL'),
    ('A CH2 CTX  RP2 NOP 6009', 'CTX', 2, 'WL'),
    ('A CH2 CTRL NOP NOP RP9 ', 'CTRL', 2, 'WL'),
    ('B CH0 BASE             ', 'BASE', 0, None),
    ('B CH0 REP3             ', 'REP3', 0, None),
    ('B CH0 CMB1 (6001)      ', 'CMB1', 0, None),
    ('B CH0 CMB2 (6003)      ', 'CMB2', 0, None),
    ('B CH1 BASE             ', 'BASE', 1, None),
    ('B CH1 REP3             ', 'REP3', 1, None),
    ('B CH1 CMB1 (6001)      ', 'CMB1', 1, None),
    ('B CH1 CMB2 (6003)      ', 'CMB2', 1, None),
    ('B CH2 BASE             ', 'BASE', 2, None),
    ('B CH2 REP3             ', 'REP3', 2, None),
    ('B CH2 CMB1 (6001)      ', 'CMB1', 2, None),
    ('B CH2 CMB2 (6003)      ', 'CMB2', 2, None),
]
P6_FIRST_ROW = 3


def p6_text():
    rows = [
        (0, 2, f'{TITLE}  P6/6  DMA LOOP CONTEXT & CHANNEL 1/2 SYMMETRY'),
        (1, 2, 'A: AFTER 3RD WORD, SAR := WL (LOOP, STOP). B: PLAIN RUN. 4 REPS, DCSR 70 FIRST'),
        (2, 5, 'CASE'), (2, 32, 'LN'), (2, 38, 'DCSR'), (2, 43, 'DF'),
    ]
    for i, (label, _l, _c, _r) in enumerate(P6_CASES):
        rows.append((P6_FIRST_ROW + i, 2, f'{i + 1:02d} {label}'))
    rows.append((24, 2, FOOTER))
    return page_text(rows)


def session_loops(lists):
    # LOOP is bit 0, so a combined instruction can only encode odd N.
    # Vary the initial count independently to detect retention of old state.
    # After W2, redirect SAR to WL. Its LOOP now targets W3 (NOP, LOOP,
    # INT+STOP), so the number of visits exposes the actual remaining count.
    cases = []
    for ch in range(3):
        for initial, count in ((2, 3), (3, 3), (4, 3), (2, 5), (2, 9), (0, 3)):
            key = f'L{initial}{count}'
            start = REPEAT(initial) if initial else NOP
            combined = REPEAT(count) | (LOOP if initial else 0)
            lists[key] = [start, NOP, combined, NOP, LOOP, INT_STOP]
            title = f'R{initial} THEN 600{count}' if initial else 'CONTROL R3'
            cases.append((f'CH{ch} {title}', key, ch, 'WL'))
    return cases


def generate(start: int, *, session=False) -> str:
    lists = LISTS.copy()
    cases = session_loops(lists) if session else P6_CASES
    addresses = {name: LIST_BASE + i * LIST_STRIDE for i, name in enumerate(lists)}

    page_texts = [
        onset_text(),
        split_text(2, '0->1', '1->2', PENS_M13 + ' (M0 ' + PENS_M0[4:24] + ')'),
        split_text(3, '1->3', '3->1', PENS_M13),
        split_text(4, '2->3', '3->2', PENS_M13),
        p5_text(),
        p6_text(),
    ]
    if session:
        # The standalone P5 is the session's six-page image starting
        # on the LOOP page. Keep its P9/P8 text for the same ROM layout.
        page_texts[0] = page_text([
            (0, 2, 'P9 RELEASE - FIRST COLOURS AFTER THE BLACK BAND'),
            (2, 2, 'C0 62 63 00   ' + ONSET_CODE + '   W WHITE R RED G GREEN K GREY'),
            (3, 2, 'KEEP THE LAST BLACK LINE AND FIRST FULL COLOUR LINE'),
            (5, 2, 'REFERENCE STRIPES ALTERNATE RED AND GREEN'),
        ])
        page_texts[3] = page_text([
            (0, 2, 'P8 MODE 0 TO 3 ABOVE / 3 TO 0 BELOW'),
            (1, 2, '55 AA F6 28 CE 33 CC FF - EACH BAND 8 LINES'),
            (2, 2, 'CAPTURE BOTH SEAMS WITH THE FIRST VISIBLE DOT'),
        ])
        page_texts[5] = page_text([
            (0, 2, 'P5 POST BRANCH COUNT - LN FROM SAR REDIRECT TO STOP'),
            (1, 2, 'CONTROL = PLAIN REPEAT. DF = REPEAT MISMATCHES'),
            (2, 5, 'CASE'), (2, 32, 'LN'), (2, 38, 'DCSR'), (2, 43, 'DF'),
            *[(3+i, 2, label) for i, (label, *_) in enumerate(cases)],
        ])
    lines = [
        f'START_PAGE equ {start}',
        f'PAGE_COUNT equ {PAGE_COUNT}',
        f'REPS       equ {REPS}',
        f'SWEEP_REPS equ {SWEEP_REPS}',
        f'ONSET_R1_DELAY equ {ONSET_R1_DELAY}',
        f'P6_REDIR_DELAY equ {P6_REDIR_DELAY}',
        f'SPLIT_BOT_BASE equ 0x{SPLIT_BOT_BASE:04X}',
        'page_text_table: dw ' + ','.join(f'page_{i}_text' for i in range(PAGE_COUNT)),
    ]
    for i, entries in enumerate(page_texts):
        lines += [f'page_{i}_text:', *entries, '    db 0xFF']

    # P5 cases: dw list : db mask, wait_lines : dw screen
    lines += [f'P5_COUNT equ {len(P5_CASES)}', 'p5_cases:']
    for i, (_label, lname, mask, extra) in enumerate(P5_CASES):
        scr = 0xC000 + (P5_FIRST_ROW + i) * 80 + 29
        lines.append(f'    dw 0x{addresses[lname]:04X} : db {mask}, {1 + extra} : dw 0x{scr:04X}')

    # P6 cases: dw list : db mask : dw sar_reg : dw redirect (0 = none) : dw screen
    lines += [f'P6_COUNT equ {len(cases)}', 'p6_cases:']
    for i, (_label, lname, ch, redir) in enumerate(cases):
        scr = 0xC000 + (P6_FIRST_ROW + i) * 80 + 32
        rd = addresses[redir] if redir else 0
        lines.append(f'    dw 0x{addresses[lname]:04X} : db {1 << ch} : dw 0x{0x6C00 + 4 * ch:04X}'
                     f' : dw 0x{rd:04X} : dw 0x{scr:04X}')

    lines += ['dma_lists:']
    for name, words in lists.items():
        assert len(words) <= 8, name
        padded = list(words) + [STOP] * (8 - len(words))
        lines.append(f'    dw ' + ','.join(f'0x{w:04X}' for w in padded) + f' ; {name} @0x{addresses[name]:04X}')
    lines += ['dma_lists_end:']

    lines += ['onset_lines:']
    for ra in range(8):
        data = onset_line(ra)
        for k in range(0, 128, 32):
            lines.append('    db ' + ','.join(f'0x{b:02X}' for b in data[k:k + 32]))
    lines += ['pal_onset: db ' + ','.join(f'0x{b:02X}' for b in PAL_ONSET)]
    lines += [f'ONSET_FIELD equ 0x{ONSET_FIELD[1]:02X}{ONSET_FIELD[0]:02X}',
              f'ONSET_BORDER equ 0x{ONSET_BORDER[1]:02X}{ONSET_BORDER[0]:02X}']

    lines += [
        'running_text:', *text([(23, 2, 'MEASURING - PLEASE WAIT...')]), '    db 0xFF',
        'done_text:', *text([(23, 2, 'DONE - PHOTOGRAPH THIS PAGE. ANY KEY OR FIRE: NEXT PAGE.')]), '    db 0xFF',
        'unlock_seq: db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE',
        'pal_m2: db 0x00,0x00, 0xFF,0x0F, 0x08,0x00',
        # Follow-up 16-colour palette (pen 1 yellow, 2 cyan, 3 magenta, 4 red,
        # 5 orange, 8 green, ...)
        'pal_p9: db '
        '0x00,0x00, 0xF0,0x0F, 0x0F,0x0F, 0xFF,0x00, '
        '0xF0,0x00, 0xF0,0x07, 0x0F,0x00, 0xFF,0x0F, '
        '0x00,0x0F, 0xF8,0x08, 0x08,0x0F, 0x8F,0x00, '
        '0x80,0x08, 0x08,0x08, 0x88,0x08, 0xF8,0x0F',
        'crtc_std: db 0,63, 1,40, 2,46, 3,0x8E, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF',
        'font:', *font(),
    ]
    return '\n'.join(lines) + '\n'


def check_glyphs():
    import pri_alias_probe
    from plus_hw_probes import EXTRA_GLYPHS
    have = set(dict(pri_alias_probe.FONT, **EXTRA_GLYPHS))
    texts = [onset_text(), p5_text(), p6_text(),
             split_text(2, '0->1', '1->2', PENS_M13)]
    texts += [split_text(3, '1->3', '3->1', PENS_M13), split_text(4, '2->3', '3->2', PENS_M13)]
    missing = set()
    for t in texts:
        for line in t:
            if '"' in line:
                addr = int(line.split('dw 0x')[1][:4], 16) - 0xC000
                assert addr % 80 + len(line.split('"')[1]) <= 80, f'row overflow: {line}'
                s = line.split('"')[1]
                missing |= {c for c in s if c not in have}
    assert not missing, f'missing glyphs: {sorted(missing)}'


def build(out_dir: Path, start: int = 0) -> Path:
    check_glyphs()
    out_dir = out_dir.resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = STEM if start == 0 else f'{STEM}-start{start:02d}'
    (out_dir / 'plus_openitems.inc').write_text(generate(start))
    sjasm = shutil.which('sjasmplus') or '/opt/homebrew/bin/sjasmplus'
    raw = out_dir / f'{stem}.bin'
    subprocess.run([
        sjasm, '--nologo', '--msg=war', f'--inc={out_dir}', f'--raw={raw}',
        f'--lst={out_dir / (stem + ".lst")}', f'--sym={out_dir / (stem + ".sym")}',
        str(HERE / 'plus_openitems_probe.asm'),
    ], check=True)
    code = raw.read_bytes()
    assert len(code) <= 0x3000, f'program too large: {len(code)} bytes'
    bank = code.ljust(0x4000, b'\0')
    payload = b'AMS!cb00' + struct.pack('<I', len(bank)) + bank
    data = b'RIFF' + struct.pack('<I', len(payload)) + payload
    cpr = out_dir / f'{stem}.cpr'
    cpr.write_bytes(data)
    print(f'{cpr}: {len(code)} bytes, sha256={hashlib.sha256(data).hexdigest()}', flush=True)
    return cpr


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--out', type=Path, default=HERE)
    ap.add_argument('--start', type=int, default=0, choices=range(PAGE_COUNT))
    ap.add_argument('--all-starts', action='store_true')
    args = ap.parse_args()
    if args.all_starts:
        for s in range(PAGE_COUNT):
            build(args.out, s)
    else:
        build(args.out, args.start)
