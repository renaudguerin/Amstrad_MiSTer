#!/usr/bin/env python3
"""Build and decode PA10, the original-Plus DMA timing diagnostic."""
import argparse
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import struct
import subprocess

from plus_hw_probes import font, text

HERE = Path(__file__).resolve().parent
VERSION = 'V1'
SHAPES = ('NN', 'HL', 'IX')
RESULT_ROWS = 64
REPS = 8
PC, SAMPLES, DURATION = range(3)
SAR0, PPR0, DCSR, DUMMY = 0x6C00, 0x6C02, 0x6C0F, 0xBF3F
NOP, INT, STOP, INT_STOP = 0x4000, 0x4010, 0x4020, 0x4030


@dataclass(frozen=True)
class Trial:
    label: str
    row: int
    col: int
    list0: str = 'idle'
    list1: str = 'idle'
    list2: str = 'idle'
    ppr: int = 0
    enable: int = 0
    target: int = DUMMY
    value: int = 0
    char: int = 53
    shape: int = 0
    mode: int = SAMPLES


# All enabled steady lists start on L8. The first two words lead up to L10.
LISTS = {
    'idle': (NOP, NOP, NOP, NOP, NOP, STOP),
    'sar_old': (NOP, NOP, NOP, STOP),
    'sar_new': (INT, STOP),
    'sar_twice': (INT, INT, STOP),
    'launch': (NOP, NOP, 0x1002, INT_STOP),
    'live': (NOP, 0x1001, INT_STOP),
    'steady': (NOP, NOP, INT, INT, STOP),
    'incoming': (INT_STOP,),
    'stop': (NOP, NOP, INT_STOP, INT_STOP),
    'plain_stop': (NOP, NOP, STOP, INT_STOP),
    'int_only': (NOP, NOP, INT, STOP),
}

# SAR old and new must share the high byte. All other lists fit at 16-byte steps.
LIST_ADDR = {name: 0x1000 + i * 16 for i, name in enumerate(LISTS)}


def ref(shape, row=2):
    return Trial(f'REF {SHAPES[shape]}', row, 12 + 22 * shape,
                 char=30, shape=shape, mode=PC)


def sweep(first_row, chars, **kw):
    return [Trial(f'{SHAPES[s]} C{c}', first_row + i, 16 + 22 * s,
                  char=c, shape=s, **kw)
            for i, c in enumerate(chars) for s in range(3)]


def mix_trials(steady, incoming, start_row):
    pair = (1 << steady) | (1 << incoming)
    lists = {f'list{steady}': 'steady', f'list{incoming}': 'incoming'}
    return [
        Trial(f'{steady}+{incoming} {name}', start_row + i, 18,
              enable=enable, char=char, target=target, value=(1 << incoming) if name == 'SOLO C54' else pair, **lists)
        for i, (name, enable, char, target) in enumerate((
            ('STEADY ONLY', 1 << steady, 53, DUMMY),
            ('BOTH EARLY', 1 << steady, 48, DCSR),
            ('ADD C53', 1 << steady, 53, DCSR),
            ('ADD C54', 1 << steady, 54, DCSR),
            ('SOLO C54', 0, 54, DCSR),
        ))
    ]


def duration(label, row, name, col=18, **kw):
    return Trial(label, row, col, list0=name, enable=1, mode=DURATION, **kw)


# The same tuples drive the assembler, screen labels, and model-result decoder.
SAR = [
    *(ref(s) for s in range(3)),
    Trial('OLD ONLY', 4, 18, list0='sar_old', enable=1),
    Trial('NEW EARLY', 5, 18, list0='sar_old', enable=1,
          target=SAR0, value=LIST_ADDR['sar_new'] & 0xFF, char=48),
    Trial('TWO INTS', 6, 18, list0='sar_old', enable=1,
          target=SAR0, value=LIST_ADDR['sar_twice'] & 0xFF, char=48),
    *sweep(8, range(50, 57), list0='sar_old', enable=1,
           target=SAR0, value=LIST_ADDR['sar_new'] & 0xFF),
]
PPR = [
    *(ref(s) for s in range(3)),
    duration('LAUNCH OLD', 3, 'launch', 18, ppr=3),
    duration('LAUNCH NEW', 3, 'launch', 54, ppr=7),
    duration('LIVE OLD', 4, 'live', 18, ppr=3),
    duration('LIVE EARLY', 4, 'live', 54, ppr=3, target=PPR0, value=7, char=48),
    *sweep(6, range(50, 57), list0='launch', enable=1, mode=DURATION,
           ppr=3, target=PPR0, value=7),
    *sweep(14, range(50, 57), list0='live', enable=1, mode=DURATION,
           ppr=3, target=PPR0, value=7),
]
ENABLE = [
    ref(0), ref(1), ref(2),
    *mix_trials(1, 2, 4), *mix_trials(0, 1, 9),
    Trial('STOP ONLY', 14, 18, list0='stop', enable=1),
    Trial('PLAIN STOP', 14, 56, list0='plain_stop', enable=1),
    *sweep(16, range(53, 58), list0='stop', enable=1, target=DCSR, value=1),
    Trial('PLAIN IX C55', 21, 56, list0='plain_stop', enable=1,
          target=DCSR, value=1, char=55, shape=2),
    # B20COLLIDE brackets INT but its archived strobes never overlap it.
    Trial('NN C54 BEFORE', 5, 58, list0='int_only', enable=1, target=DCSR, value=0x41, char=54),
    Trial('IX C55 OVERLAP', 6, 58, list0='int_only', enable=1, target=DCSR, value=0x41, char=55, shape=2),
    Trial('NN C55 AFTER', 7, 58, list0='int_only', enable=1, target=DCSR, value=0x41, char=55),
]
PAGES = (SAR, PPR, ENABLE)
TITLES = ('SAR WRITE PHASE', 'PPR WRITE PHASE', 'ENABLE AND STOP')


def page_text(page):
    head = [(0, 2, f'PA10 {VERSION}  {page + 1}/{len(PAGES)}  {TITLES[page]}  R0=63 R2=51 R3=8C R9=7  8 REPS'),
            (1, 2, 'REF PC, DCSR, DF.  NN=LD (NN),A  HL=LD (HL),A  IX=LD (IX+0),N'),
            *((t.row, t.col - 10, t.label) for t in PAGES[page] if t.mode == PC)]
    shape_header = [(7 if page == 0 else 5 if page == 1 else 15, 12 + 22 * s,
                     f'{name}  ' + ('LN  S  DF' if page == 1 else 'L0 L1 L2 L3 DF'))
                    for s, name in enumerate(SHAPES)]
    if page == 0:
        body = [*shape_header, *((8 + i, 2, f'C{c}') for i, c in enumerate(range(50, 57))),
                (17, 2, 'DMA0 SAR LOW BYTE REDIRECTS FROM NOP,STOP TO INT,STOP.'),
                (18, 2, 'L0-L3: DCSR AFTER L10-L13.  40=DMA0 INT, 01=DMA0 ENABLED.'),
                (19, 2, '41 41 SHOWS TWO EXECUTIONS OF THE NEW INT WORD.')]
        labels = SAR[3:6]
    elif page == 1:
        body = [*shape_header, (5, 2, 'LAUNCH'), (13, 2, 'LIVE'),
                *((start + i, 2, f'C{c}') for start in (6, 14)
                  for i, c in enumerate(range(50, 57))),
                *((13, 12 + 22 * s, f'{name}  LN  S  DF') for s, name in enumerate(SHAPES)),
                (21, 2, 'LAUNCH: PAUSE 2 AT L10. LIVE: PAUSE 1 AT L9. PPR0 03 -> 07.'),
                (22, 2, 'LN: STOP LINE MINUS L10 (HEX). S: DCSR AT STOP. FFFF: TIMEOUT.')]
        labels = PPR[3:7]
    else:
        body = [(3, 2, 'STEADY+ADD      L0 L1 L2 L3 DF   (L0-L3: DCSR AFTER L10-L13)'),
                (4, 40, 'INT/W1C 41        L0 L1 L2 L3 DF'),
                *shape_header, *((16 + i, 2, f'C{c}') for i, c in enumerate(range(53, 58))),
                (22, 2, 'INT BITS 40/20/10 FOR DMA0/1/2. ENABLE BITS 01/02/04.')]
        labels = ENABLE[3:15] + ENABLE[-4:]
    for case in labels:
        col = 2 if case.col == 18 else 39 if case.col == 54 else 40
        body.append((case.row, col, case.label))
    return head + body + [(24, 2, 'DF=00 MEANS ALL 8 TRIALS AGREED. RESULTS IN HEX.')]


def generate(start):
    code = [f'START_PAGE equ {start}', f'PAGE_COUNT equ {len(PAGES)}',
            f'RESULT_ROWS equ {RESULT_ROWS}', f'REPS equ {REPS}',
            'page_text_table: dw ' + ','.join(f'page_{p}_text' for p in range(len(PAGES))),
            'page_case_table: dw ' + ','.join(f'page_{p}_cases' for p in range(len(PAGES))),
            'page_counts: db ' + ','.join(str(len(cases)) for cases in PAGES)]
    for page, cases in enumerate(PAGES):
        assert len(cases) <= RESULT_ROWS
        code += [f'page_{page}_text:', *text(page_text(page)), '    db 0xFF',
                 f'page_{page}_cases:']
        for t in cases:
            # PA9 NN C52 starts at offset 460. Subtract one extra microsecond
            # for the early enable patch (8 us, 7 bytes).
            offset = 459 + (t.char - 52) + 3 - (3, 1, 5)[t.shape]
            screen = 0xC000 + t.row * 80 + t.col
            code += [
                f'    dw {LIST_ADDR[t.list0]}, {LIST_ADDR[t.list1]}, {LIST_ADDR[t.list2]}',
                f'    dw {t.target}, {offset}, {screen}',
                f'    db {t.ppr}, {t.enable}, {t.value}, {t.shape}, {t.mode}, 0',
            ]
    code += ['dma_lists:']
    assert len({LIST_ADDR[name] >> 8 for name in ('sar_old', 'sar_new', 'sar_twice')}) == 1
    for words in LISTS.values():
        assert len(words) < 8
        code += ['    dw ' + ','.join(map(str, (*words, *((STOP,) * (8 - len(words))))))]
    code += ['dma_lists_end:',
             'progress_text:', *text([(23, 2, 'RUNNING - PLEASE WAIT')]), '    db 0xFF',
             'done_text:', *text([(23, 2, 'DONE - PHOTOGRAPH THIS PAGE. ANY KEY OR FIRE: NEXT PAGE.')]), '    db 0xFF',
             'unlock_seq: db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE',
             'palette: db 0x00,0x00, 0xFF,0x0F, 0x08,0x00',
             'crtc_sonic: db 0,63, 1,40, 2,51, 3,0x8C, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF',
             'font:', *font()]
    return '\n'.join(code) + '\n'


def build(destination, start=0):
    destination = Path(destination).resolve()
    destination.mkdir(parents=True, exist_ok=True)
    stem = 'pa10-dma-probe' if start == 0 else f'pa10-dma-probe-start{start:02d}'
    (destination / 'pa10_dma_probe.inc').write_text(generate(start))
    raw = destination / f'{stem}.bin'
    subprocess.run([
        'sjasmplus', '--nologo', '--msg=war', f'--inc={destination}', f'--raw={raw}',
        f'--lst={destination / (stem + ".lst")}', f'--sym={destination / (stem + ".sym")}',
        str(HERE / 'pa10_dma_probe.asm'),
    ], check=True)
    code = raw.read_bytes()
    assert len(code) <= 0x3000, 'program must stay below B000'
    bank = code.ljust(0x4000, b'\0')
    payload = b'AMS!cb00' + struct.pack('<I', len(bank)) + bank
    data = b'RIFF' + struct.pack('<I', len(payload)) + payload
    cpr = destination / f'{stem}.cpr'
    cpr.write_bytes(data)
    print(f'{cpr}: {len(code)} bytes, sha256={hashlib.sha256(data).hexdigest()}', flush=True)
    return cpr


def page_fields(path, page):
    """Read the same fields the cartridge displays, in execution order."""
    data = json.loads(Path(path).read_text())
    if (data['page'], data['status']) != (page, 0x80) or len(data['records']) < len(PAGES[page]):
        raise ValueError(f'{path}: incomplete or wrong page (expected {page + 1})')
    for trial, row in zip(PAGES[page], data['records']):
        if len(row) != 16 or row[5] != REPS or not 0 <= row[4] < REPS:
            raise ValueError(f'{path}: invalid trial record for {trial.label}: {row}')
        if trial.mode == SAMPLES:
            values = tuple(f'{b:02X}' for b in row[:4])
        else:
            values = (f'{row[1]:02X}{row[0]:02X}', f'{row[2]:02X}')
        yield trial, (*values, f'{row[4]:02X}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output-dir', type=Path,
                        default=HERE.parents[1] / 'output_files/pa10-dma-probe')
    parser.add_argument('--start', type=int, choices=range(len(PAGES)), default=0)
    parser.add_argument('--decode', type=Path, help='decode a harness JSON instead of building')
    args = parser.parse_args()
    if args.decode:
        for trial, fields in page_fields(args.decode, args.start):
            print(f'{trial.row:02d}/{trial.col:02d}  {trial.label:<16}  {" ".join(fields)}')
    else:
        build(args.output_dir, args.start)
