#!/usr/bin/env python3
"""Write the generated includes for session_parity.asm and session_ivm.asm.

session_font.inc is the shared probe font. tags.bin holds the Z9V row tags:
for each raster plane RA 0-7, rows 6-11 start with 80h|row, 80h|RA twice,
then a row marker at byte 10+4*(row-6) and an RA marker at byte 40+4*RA.
"""
import sys
from pathlib import Path

from plus_hw_probes import font

out = Path(sys.argv[1])
out.mkdir(parents=True, exist_ok=True)
(out / 'session_font.inc').write_text('\n'.join(font()) + '\n')
tags = bytearray()
for ra in range(8):
    for row in range(6, 12):
        line = bytearray(80)
        line[:4] = bytes([0x80 | row, 0x80 | ra]) * 2
        line[10 + 4 * (row - 6):12 + 4 * (row - 6)] = b'\xff\xff'
        line[40 + 4 * ra:42 + 4 * ra] = b'\xff\xff'
        tags.extend(line)
(out / 'tags.bin').write_bytes(tags)
