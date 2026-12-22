#!/usr/bin/env python3
"""Build the second CPC probe disk with sjasmplus. RUN"C starts it."""
import argparse
import hashlib
from pathlib import Path
import subprocess

from classic_b25 import disk
from plus_hw_probes import font

HERE = Path(__file__).resolve().parent


def common():
    """Import the first disk's timing and text engine without changing its source."""
    source = (HERE / 'crtc_probe_batch.asm').read_text()

    def span(start, stop):
        first = source.index(start)
        return source[first:source.index(stop, first)]

    return ''.join([
        span('    org 0x1000', '    macro till'),
        # Short waits can share a single NOP sled. CALL and RET cost 8 us.
        '''    macro till time
        if (time)-T >= 8 && (time)-T < 56
            call pad_end-((time)-T-8)
        elseif (time)-T
            delay (time)-T
        endif
T = time
    endm
    ds 48,0
pad_end: ret
''',
        span('; Write a register', '    ld a,(first_page)'),
        '    jp show_results\n',
        span('; Keep the first repeat', '    ld hl,predictions0'),
        span('    call top_left\n.item:', '    call judge'),
        span('    call on_page : jr nz,.skip', '    inc de : ld a,(verdict)'),
        span('.skip:\n    call next_row', '    ld hl,good_text'),
        '    ld de,0xc000+80*24 : ld hl,keys_text : jp print\n',
        span('top_left:', '; Compare with both'),
        span('ITEM_TEXT   equ', '; ---'),
        span('script_other:', '; Simulated values'),
        span('mask:       dw', '    assert $ < STATUS'),
    ])


def trials(chip):
    """Page breaks and row order are also the photographic record IDs."""
    code, script = [], [f'script{chip}:']
    count = height = 0

    def group(title, position=''):
        nonlocal height
        if position:
            script.append(f'    db ITEM_{position}')
            height = 0
        assert len(title) <= 39
        script.append(f'    heading "{title}"')
        height += 1

    def row(name, macro, *args):
        nonlocal count, height
        label = f't{chip}_{count}'
        code.append(f'{label}: {macro} ' + ','.join(map(str, args)))
        assert len(name) <= 18 and height < 22, (height, name)
        script.append(f'    row {label},0,"{count:03} {name}"')
        count += 1
        height += 1

    def cancellation():
        group('N R2 AWAY. IRQ AFTER 52 LINES')
        for k, label in enumerate(('* OUTI 44', 'OUTI 45', '* OUTI 46', 'OUT N A', '* OUT C 46')):
            row(label, 'cancel', k)

    if chip == 0:
        group('A LATE ENTRY ODD FRAME R9 C0 R6')
        for flip in (0, 1):
            for r9 in (6, 5, 7):
                for c in ((2, 3, 12, 15) if r9 == 6 else (2, 15)):
                    row(f'{r9} AT {c} R6={1-flip}', 'late', r9, c, flip, 39, 0)
        row('* NO R8', 'late', 6, 100, 0, 39, 0)
        row('* R8=1 AT 1', 'late', 6, 1, 0, 39, 1)
        group('A LINE 71 MARKER', 'COLUMN')
        for marker in (0, 38):
            for c in (100, 2, 12):
                row(f'R7={marker} ' + ('* NO R8' if c == 100 else f'AT {c}'), 'late', 6, c, 0, marker, 0)
        group('B R8 AT C9=6 OR 7. I=IVM R=R9 HIGH')
        for even, field in enumerate('OE'):
            for kind, tag in enumerate(('6', '7I', '7R')):
                for c in ((0, 1, 2) if kind == 0 else (100, 0, 1, 2)):
                    if even and kind == 0 and c == 0:
                        group('B EVEN FRAME CONTINUED', 'PAGE')
                    row(f'{field} {tag} ' + ('* NO FINAL' if c == 100 else f'AT {c}'), 'entry', even, kind, c)
        group('C R9=5 C9=4 ENTRY ON ROW 36 OR 37')
        for even, field in enumerate('OE'):
            for odd in (0, 1):
                row(f'{field} ROW {36+odd}', 'odd_row', even, odd)
        group('D R9 CHANGE BEFORE EXIT P=PREVIOUS', 'COLUMN')
        for even, field in enumerate('OE'):
            if even:
                group('D EVEN FRAME', 'PAGE')
            for old in (6, 7):
                for c in (-1, 0, 1, 2, 12, 100):
                    when = {-1: 'P', 100: '* STAY'}.get(c, f'AT {c}')
                    row(f'{field} {old} TO {old-1} {when}', 'leave', even, old, c)
        group('E R8 ON OR OFF ON FINAL LINE')
        for c in (1, 2, 3, 8, 15):
            row(f'ON AT {c}', 'extra', 0, c)
        group('E R8 OFF ON FINAL LINE', 'COLUMN')
        for c in (1, 2, 3, 8, 15, 50):
            row(f'OFF AT {c}', 'extra', 1, c)
        group('G ADJUSTMENT AND ADDITIONAL LINE')
        for change in (0, 1, 2, 3):
            row(('* R8=0', '* R8=1', 'R5=12 ON EXTRA', 'R7=40 ON EXTRA')[change], 'adjust', change)
        for c in (0, 1, 2, 3, 12):
            row(f'R5 ZERO AT {c}', 'clear_back', c)
        group('F FIRST LINE OF ROW 33. FAST VSYNC', 'PAGE')
        for even, field in enumerate('OE'):
            for reg in (8, 7):
                for c in (2, 12, 29, 40):
                    row(f'{field} R{reg} AT {c}', 'pin', even, reg, c, 0)
            row(f'* {field} NO WRITE', 'pin', even, 0, 0, 0)
        group('F R7 AT 12. SAMPLE OFFSET IN US', 'COLUMN')
        for even, field in enumerate('OE'):
            for offset in range(1, 7):
                row(f'{field} OFFSET {offset}', 'pin', even, 7, 12, offset)
        group('F R7=39 ON LINE 72')
        for r5 in (0, 4):
            for mode in (1, 3):
                row(f'R5={r5} R8={mode}', 'pin_adj', r5, mode)
        group('Q R4=39 C9=3', 'PAGE')
        for c in (29, 61, 62, 63, 64, 65):
            row(f'AT {c}', 'edge4', c)
        cancellation()
        group('S SAME PRIOR REVERSE ORDER', 'COLUMN')
        for even, field in enumerate('OE'):
            for r9, c9, order in ((5, 4, 0), (5, 4, 1), (5, 4, 2), (5, 5, 0),
                                  (5, 5, 1), (7, 6, 0), (7, 7, 0), (6, 6, 0)):
                row(f'{field} R9={r9} C9={c9} {"SPR"[order]}', 'edge9', even, r9, c9, order)
    else:
        group('H STATUS BIT 5 R6=40 EVEN FRAME')
        for mode, r9, r5 in ((1, 7, 2), (1, 7, 8), (3, 5, 2), (3, 5, 3), (3, 6, 3), (3, 6, 7)):
            row(f'R8={mode} R9={r9} R5={r5}', 'status', mode, r9, r5)
        group('J R4=39 DURING R5=12')
        for c in (0, 12, 63):
            row('* NO WRITE' if not c else f'AT {c}', 'rematch', c)
        group('J R5=0 AT C5=1 OR C5=3')
        for mode in (0, 1, 3):
            for c in (12, 62):
                row(f'R8={mode} AT {c}', 'zero', mode, c)
        group('K R8=0 ON ROW 33 EVEN FRAME', 'COLUMN')
        for c in (-1, 1, 12, 29, 31, 32, 40, 100):
            row('* NO WRITE' if c == 100 else f'AT {c}', 'mid', c)
        group('K R7=32 ON LAST LINE')
        for c in (12, 62, 63, 64):
            row(f'AT {c}', 'terminal', c)
        group('L R0=87 ON ORDINARY LINE')
        for c in (62, 63, 64):
            row(f'AT {c}', 'widen', c)
        group('M OUTI AT ROLLOVER 64=NEXT', 'PAGE')
        for reg in (0, 7, 4, 9, 5, 15, 6, 8):
            if reg == 6:
                group('M OUTI R6 STATUS AND R8 IVM', 'COLUMN')
            for c in ((61, 62, 63) if reg == 8 else (62, 63, 64)):
                label = {5: 'R5 TO 1', 15: 'R5 TO 0'}.get(reg, f'R{reg}')
                row(f'{label} AT {c}', 'matrix', reg, c)
        cancellation()
        group('P ACTIVE VSYNC R0=0')
        for c in (-1, 0, 10):
            row('* NORMAL' if c < 0 else f'AT {c}', 'pause_vs', c)
        group('J CLEAR ON FIRST ADJUSTMENT LINE')
        for total, c in ((10, 2), (10, 63), (1, 62), (1, 63)):
            row(f'R5={total} AT {c}', 'first_clear', total, c)
    print(f'CRTC {chip}: {count} rows')
    return '\n'.join(code + script + ['    db 0', ''])


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    (out / 'session_font.inc').write_text('\n'.join(font()) + '\n')
    (out / 'batch.inc').write_text(common())
    (out / 'trials.inc').write_text(trials(0) + trials(1))
    raw = out / 'C.BIN'
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', f'--inc={out}', f'--inc={HERE}',
                    f'--raw={raw}', f'--sym={out / "C.sym"}', str(HERE / 'crtc_probe2.asm')], check=True)
    image = disk(raw.read_bytes(), b'C       BIN', b'CRTC probe 2')
    (out / 'CRTC2.DSK').write_bytes(image)
    for name in ('C.BIN', 'CRTC2.DSK'):
        print(hashlib.sha256((out / name).read_bytes()).hexdigest() + '  ' + name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    build(parser.parse_args().output.resolve())
