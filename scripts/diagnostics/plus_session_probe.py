#!/usr/bin/env python3
"""Standalone 6128 Plus probes for the December 2026 timing session.

WALK enters from RAM with lower ROM off. Its Space hook runs after the
tables, before P4TAG synchronises or in place of 68 us of P3 frame-tail
delay. The kit standalones enter from ROM with no keys. The timed trials
and their sync routines are identical.
"""
import struct
import subprocess
import tempfile
from pathlib import Path

from plus_hw_probes import font

HERE = Path(__file__).resolve().parent


def assemble(source, work, *defines):
    raw = work / 'program.bin'
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', f'--inc={work}',
                    f'--inc={HERE}', f'--raw={raw}',
                    *['-D' + name for name in defines], source], cwd=work, check=True)
    return raw.read_bytes()


def cartridge(rom):
    assert len(rom) <= 16384
    data = b'AMS!cb00' + struct.pack('<I', 16384) + rom.ljust(16384, b'\0')
    return b'RIFF' + struct.pack('<I', len(data)) + data


def timing_page(page):
    trials = []
    if page == 'P2':
        title = 'P2 PRI    COUNT  FIRST TICK (9 US)    FF FF = NO ENTRY'
        for label, action in [('CONTROL', 'ds 12,0'),
                              ('MASK', 'ld a,100 : ld (PRI),a : xor a : ld (PRI),a')]:
            trials.append((label, ['call sync', 'delay 60*64', action, 'call observe']))
        # PRI=2 compares on the third raster after frame origin. Sweep
        # MRER D4 across C0=47, one character after raw HSYNC rises.
        for offset in range(-6, 5):
            trials.append((f'D4 {offset:+d}', [
                'ld a,2 : ld (PRI),a', 'call sync',
                f'delay 74*64+47-6+({offset})', 'reset_irq', 'call observe']))
    elif page == 'P4':
        title = 'P4   R0 TARGET / OFFSET   VS EARLY / VS LATE / STATUS 1'
        # Write on the last raster before VS. An admitted wrap starts VS.
        # SPLT=239 shares the line. Retain status 1 after restoration
        # as a control. Use the visible stripe companion for the address.
        for target in range(3):
            for phase in range(-2, 2):
                trials.append((f'IN {target} {phase:+d}', [
                    'ld a,239 : ld (SPLT),a', 'ld hl,0x0030 : ld (SSA),hl',
                    'ld bc,0xbc00 : out (c),c', 'call sync',
                    f'delay 311*64+{target}-5+({phase})', f'ld bc,0xbd00+{target}',
                    'out (c),c', 'sample 0xbe00', 'ld bc,0xbd3f : out (c),c',
                    'sample 0xbe01', 'ld bc,0xbc02 : out (c),c',
                    'ld b,0xbf : in a,(c) : ld (0xbe02),a', 'call capture']))
        for target in range(3):
            trials.append((f'OUT {target}', [
                'call sync', 'delay 311*64-25', f'crtc 0,{target}',
                'ld bc,0xbd3f : out (c),c', 'sample 0xbe00',
                'delay 64', 'sample 0xbe01', 'ld bc,0xbc02 : out (c),c',
                'ld b,0xbf : in a,(c) : ld (0xbe02),a', 'call capture']))
    elif page == 'P6':
        title = "P6   IRQ COUNT / 9 US TICK    OR    VS AT LINES 7 8 10"
        for period in (15, 16, 17):
            trials.append((f"HS {period}", [
                "call sync", "delay 82*64", "crtc 2,0", "crtc 3,0x80",
                f"crtc 0,{period-1}", "reset_irq", "call observe"]))
        for line in (0, 1, 4, 7):
            trials.append((f"VS {line}", [
                "call sync", f"delay {line}*64+4", "crtc 3,0xce" if line else "crtc 3,0x8e",
                f"delay {(7-line)*64+10}", "sample 0xbe00", "delay 64-13",
                "sample 0xbe01", "delay 128-13", "sample 0xbe02", "call capture"]))
    code = []
    labels = []
    for i, (label, body) in enumerate(trials):
        row = 0xc000 + 80*(3+i)
        code += [f'ld hl,label{i} : ld de,{row+4} : call print']
        labels.append(f'label{i}: db "{label}",0')
        for col in (22, 47):
            code += [f'ld hl,{row+col} : ld (screen),hl', 'call prepare', *body, 'call show']
    return '\n'.join('    '+line for line in code) + '\n', '\n'.join(
        [f'title: db "{title}",0', *labels]) + '\n'


def r0_view():
    # Keep VS away from the visible seam. R1 on the tested raster equals
    # the new R0 so the split and terminal consumers see the same write.
    # The pre-split page has a left bar. The SSA page has a right bar.
    code = []
    labels = ['title: db "P4  R0 / PHASE     LEFT BASE     RIGHT SSA",0']
    for page, offset in [(0, 0), (1, 1536)]:
        for n in range(5):
            # Repeat a thick vertical stripe in each possible following
            # row. Short lines can advance the pointer by extra bytes.
            addr = 0xc000 + offset + (0 if page else 6*80) + n*80 + (48 if page else 12)
            code.append(f'    ld hl,{addr} : call stripe')
    code.append('cycle:')
    for target in range(3):
        for phase in range(-2, 2):
            key = f'tag{len(labels)}'
            labels.append(f'{key}: db "R0 {target} PHASE {phase:+d}",0')
            code += ['    call rising', f'    ld hl,{key} : ld de,0xc000+2*80+5 : call print',
                     '    call sync', '    delay (72+54)*64+4',
                     '    ld hl,0x0033 : ld (SSA),hl', '    ld a,55 : ld (SPLT),a',
                     f'    crtc 1,{target}', '    ld bc,0xbc00 : out (c),c',
                     f'    delay 64-4-8-6-14-7+{target}-5+({phase})',
                     f'    ld bc,0xbd00+{target} : out (c),c', '    sample 0xbe00',
                     '    ld bc,0xbd3f : out (c),c', '    crtc 1,40',
                     '    xor a : ld (SPLT),a', '    ld bc,0x7f10 : out (c),c',
                     '    ld a,0x4c : out (c),a', '    delay 27*64',
                     '    ld bc,0x7f10 : out (c),c', '    ld a,0x54 : out (c),a']
    code += ['    jp cycle', 'stripe:', '    ld b,8', '.row:',
             '    push hl : ld d,h : ld e,l : inc de : push bc',
             '    ld (hl),255 : ld bc,7 : ldir : pop bc : pop hl',
             '    ld de,0x800 : add hl,de : djnz .row', '    ret']
    return '\n'.join(code)+'\n', '\n'.join(labels)+'\n'


def split_page(r5, width):
    # A terminal split changes line 1 onwards. Keep the same legend in
    # all three address ranges, with the selected base printed in row 1.
    # R5=8 ends on row 37, raster 7. The comparator uses only five
    # row bits and three raster bits. The other pages end on 38/7.
    select = 47 if r5 else 55
    code = ['    crtc 4,' + str(37 if r5 else 38), f'    crtc 5,{r5}',
            f'    crtc 1,{width}', '    crtc 6,5']
    labels = []
    for bank, name in enumerate(('BASE', 'OLD', 'NEW')):
        for row, text in enumerate((f'P3 R5 {r5} R1 {width}   {name}',
                                   'SSA  -4 -3 -2 -1  0 +1 +2    SPLT  -4 -3 -2 -1  0 +1 +2')):
            label = f'legend{bank}_{row}'
            addr = 0xc000 + 512*bank + (row+1)*width*2 + 4
            code += [f'    ld hl,{label} : ld de,{addr} : call print']
            labels.append(f'{label}: db "{text}",0')
    # Keep timing constant when switching the highlighted phase. Every
    # frame starts in the non-visible tail, 72 lines before the origin.
    code += ['    call sync']
    for i in range(14):
        x = i % 7
        phase = x - 4
        is_ssa = i < 7
        marker = (9 if is_ssa else 39) + 3*x
        initial = 49 if is_ssa else 50
        target = 'SSA' if is_ssa else 'SPLT'
        code += [f'start{i}: ld a,8 : ld (visits),a', f'cell{i}:',
                 f'    ld hl,{initial} : ld (SSA),hl',
                 f'    ld a,{select if is_ssa else 0} : ld (SPLT),a']
        # Production T80 traces put the write strobe four characters
        # before the nominal delay endpoint. Compensate on both sides.
        code += [f'    delay 72*64-1-6-8-6-6+4+({phase})',
                 f'    ld a,{50 if is_ssa else select} : ld ({target}),a',
                 '    delay 40', '    xor a : ld (SPLT),a']
        # Mark the active column on row three of every possible page.
        for bank in range(3):
            addr = 0xc000 + bank*512 + 6*width + marker + 0x1000
            code += [f'    ld a,255 : ld ({addr}),a']
        code += [f'    delay 210*64-4-({phase})', '    xor a']
        for bank in range(3):
            addr = 0xc000 + bank*512 + 6*width + marker + 0x1000
            code += [f'    ld ({addr}),a']
        # Loop once per 312-line frame. JP cc takes 3 us on both paths.
        # Cost since C0=63: 13540 + 1823 - phase, including next setup.
        code += ['    ld a,(visits) : dec a : ld (visits),a',
                 '    push af', '    delay 1823', '    pop af',
                 f'    jp nz,again{i}', f'    jp start{(i+1)%14}', f'again{i}:',
                 '    ds 6,0', f'    jp cell{i}']
    return '\n'.join(code)+'\n', '\n'.join(['title: db 0', 'visits: db 0', *labels])+'\n'


def build(out, name):
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        work = Path(tmp)
        if name in ('P5', 'P8'):
            import plus_openitems_probe
            (work / 'plus_openitems.inc').write_text(plus_openitems_probe.generate(5 if name == 'P5' else 3, session=True))
            rom = assemble(HERE / 'plus_openitems_probe.asm', work, 'EQUAL_RATE')
        else:
            if name == 'P4TAG':
                code, labels = r0_view()
            elif name.startswith('P3'):
                code, labels = split_page(*{'P3ZERO': (0, 40), 'P3ADJ': (8, 40), 'P3WIDE': (0, 63)}[name])
            else:
                code, labels = timing_page(name)
            (work / 'session_font.inc').write_text('\n'.join(font()) + '\n')
            (work / 'trials.inc').write_text(code)
            (work / 'labels.inc').write_text(labels)
            rom = assemble(HERE / 'session_plus.asm', work)
    path = out / (name + '.CPR')
    path.write_bytes(cartridge(rom))
    return path
