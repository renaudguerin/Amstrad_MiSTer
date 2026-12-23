#!/usr/bin/env python3
"""Build the third CPC probe disk with sjasmplus. RUN"C starts it."""
import argparse
import hashlib
from pathlib import Path
import subprocess

from classic_b25 import disk
from crtc_probe2 import common
from plus_hw_probes import font

HERE = Path(__file__).resolve().parent


def swap(text, old, new):
    assert text.count(old) == 1, (old, text.count(old))
    return text.replace(old, new)


def batch():
    """The timing and text engine, with two passes and the pages of this disk."""
    text = swap(common(), 'repeats:     db 4', 'repeats:     db 2')
    text = swap(text, '    jp show_results\n', '    jp exit_batch\n')
    return swap(text, 'ld hl,legend_text : ld de', 'jp legend8 : ld de')


def second_disk():
    """The trial macros of the second disk, and its picture loop."""
    source = (HERE / 'crtc_probe2.asm').read_text()
    marks = [source.index(mark) for mark in
             ('show_results:', '    include "trials.inc"', '; Repeat the experiment', '; Each raster has')]
    engine = swap(source[marks[0]:marks[1]], 'call draw_page', 'call draw_merged')
    return engine, source[marks[2]:marks[3]]


# Heading, then (name, macro, arguments). The number on the screen is the position
# in the list. COLUMN moves to the right half. A name after '-' prints no mask.
COLUMN = 'COLUMN'
TRIALS = {
    0: [
        'R8 ENTRY ON ROW 38',
        ('* B040 E AT 1', 'entry', 1, 1, 1),
        ('E LATE R9 AT 1', 'burst_high'),
        *((f'O R9=5 C9=4 AT {c}', 'bare', c) for c in (1, 2)),
        *((f'-E R5=8 C9=6 AT {c}', 'armed', c) for c in (1, 2)),
        'LAST ROW R8 AT 12 OR AS SHOWN',
        *((f'{field} R4={r4} R9={r9}', 'add_case', even, r4, r9)
          for r9 in (7, 6) for even, field in enumerate('OE') for r4 in (37, 38)),
        *((f'-E HOLD R4={r4} R9=7', 'steady', r4) for r4 in (37, 38)),
        *((f'-END R8 {to} AT {c}', 'lateadd', was, c)
          for was, to in enumerate(('ON', 'OFF')) for c in (63, 64)),
        COLUMN, 'ADJUSTMENT',
        ('G089 R5 FIRST', 'reversed'),
        'HSYNC R3 TO 15  IRQ BIT',
        ('* OUTI AT 58', 'collision', 58, 0),
        ('OUTI AT 59', 'collision', 59, 0),
        ('* OUTI AT 60', 'collision', 60, 0),
        ('* OUT AT 60', 'collision', 60, 1),
        'VS AFTER EARLY R7 MATCH',
        *((name, 'rearm', kind) for kind, name in enumerate((
            '* 35 TO 36', '* REMATCH 35', '* 0 TO 0', '* CLEAR TO 0', '38 TO 0',
            '38 TO ADJUST', '35 TO 36 ISM', '35 TO 36 IVM'))),
        'HS OUTI 033 TO 036   VS EXIT 037',
        ('* 11 TO 11 AT 56', 'terminal_irq', 11, 56, 11),
        ('* 11 TO 15 AT 55', 'terminal_irq', 11, 55, 15),
        ('11 TO 15 AT 56', 'terminal_irq', 11, 56, 15),
        ('12 TO 0 AT 57', 'terminal_irq', 12, 57, 0),
        ('35 TO 36 IVM EXIT', 'exit_ivm'),
    ],
    1: [
        'M053 IVM AT END OF LINE',
        ('M052 FREE', 'matrix', 8, 62),
        ('* M053 FREE', 'matrix', 8, 63),
        ('M053 LOCK ODD', 'locked', 0),
        ('M053 LOCK EVEN', 'locked', 1),
        'R6 STATUS BIT 5',
        *((f'{op} C9={raster} AT {c}', 'status6', held, raster, c)
          for held, op in enumerate(('OUT', 'OUTI'))
          for raster, c in ((0, 0), (0, 1), (0, 2), (0, 12), (1, 0), (1, 12))),
        'EVEN FIELD MIDPOINT',
        ('R7=33 AT 2.40', 'mid_compare', 0),
        ('R8 OFF 8 ON 20', 'mid_compare', 1),
        COLUMN, 'EVEN FRAME VSYNC',
        *((f'R8 OFF AT {c}', 'mid', c) for c in range(33, 40)),
        *((f'ONSET OFFSET {c}', 'onset', c) for c in (4, 5, 6)),
        'SHORT LINES DURING VSYNC',
        *((f'R0={r0} FOR {time} US', 'width', r0, time)
          for r0, time in ((0, 14), (0, 16), (0, 18), (1, 32))),
        'M031 OUTI R0 TO 87',
        *((f'SAMPLE AT {c}', 'split', c) for c in (17, 23, 24, 25, 26)),
    ],
}
# CRTC 0 trials 038 to 045, which run after the others.
EXITS = [(f'{"* " if c == 12 else ""}{field} {r9} TO {13 - r9} W9 {c}', 'exit_case', even, r9, c)
         for r9 in (6, 7) for even, field in enumerate('OE') for c in (12, 48)]


def tables(chip, items, first=0):
    """The code of each trial and the script that prints and runs it."""
    code, script, number = [], [], first
    for item in items:
        if item == COLUMN:
            script.append('    db ITEM_COLUMN')
        elif isinstance(item, str):
            script.append(f'    heading "{item}"')
        else:
            name, macro, *args = item
            label = f't{chip}_{number}'
            code.append(f'{label}: {macro} ' + ','.join(map(str, args)))
            option = 'NO_MASK' if name.startswith('-') else 0
            script.append(f'    row {label},{option},"{number:03} {name.lstrip("-")}"')
            number += 1
    print(f'CRTC {chip}: trials {first} to {number - 1}')
    return code, script


def trials():
    code0, script0 = tables(0, TRIALS[0])
    code1, script1 = tables(1, TRIALS[1])
    codex, scriptx = tables(0, EXITS, len(code0))
    main = [*code0, 'script0:', *script0, '    db 0', *code1, 'script1:', *script1, '    db 0',
            'extend_byte: db 0x8f', 'zero_byte: db 0x80', 'eleven_byte: db 0x8b', '']
    rows = [line for line in script0 + scriptx if line.startswith('    row')]
    exits = ['exit_table: dw ' + ','.join(line.split(':')[0] for line in codex), *codex,
             'merged:', *rows[:23], '    db ITEM_COLUMN', *rows[23:], '    db 0', '']
    return '\n'.join(main), '\n'.join(exits)


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    engine, repeat = second_disk()
    main, exits = trials()
    for name, text in (('session_font.inc', '\n'.join(font()) + '\n'), ('batch.inc', batch()),
                       ('engine.inc', engine), ('repeat.inc', repeat),
                       ('trials.inc', main), ('exits.inc', exits)):
        (out / name).write_text(text)
    raw = out / 'C.BIN'
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', f'--inc={out}', f'--inc={HERE}',
                    f'--raw={raw}', f'--sym={out / "C.sym"}', str(HERE / 'crtc_probe3.asm')], check=True)
    (out / 'CRTC3.DSK').write_bytes(disk(raw.read_bytes(), b'C       BIN', b'CRTC3 D10'))
    for name in ('C.BIN', 'CRTC3.DSK'):
        print(hashlib.sha256((out / name).read_bytes()).hexdigest() + '  ' + name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    build(parser.parse_args().output.resolve())
