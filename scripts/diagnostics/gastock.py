#!/usr/bin/env python3
"""Rebuild GASTOCK.BIN, photographed on a CPC 464, a 664 and two 6128s on 24 December 2026.

    python3 scripts/diagnostics/gastock.py OUTPUT_DIRECTORY

Writes GASTOCK.BIN for sim/classic_gastock_test.cpp, and the digits.bin that the
program prints with. gastock.sha256 holds the digest of the program that ran on
the four machines. Requires sjasmplus.

Bands 1 to 4 are stairs. Each step is one white Mode 2 dot, five lines high, and
moves one dot to the right. The first step that shows is where the picture returns
after the cut. Dot 0 is the first dot of the byte on show at C0=13, where the cut
lands. A white guide on dots 23 to 38 gives the scale on a photograph. Bands 5
and 6 ask for Mode 1 inside the HSYNC. The bar turns yellow if the Gate Array's
sync ends there, and stays white if it had closed before.
"""
import subprocess
import sys
from pathlib import Path

SOURCE = Path(__file__).resolve().with_name("gastock.asm")
STEPS = range(6, 13)
STEP_LINES, BAR_LINES = 5, 14
# (label, instruction that cuts, Gate Array sync open at the cut, mode bar)
BANDS = [
    ("1 SHUT INI", "INI_", False, False), ("2 OPEN INI", "INI_", True, False),
    ("3 SHUT OUT", "OUT_", False, False), ("4 OPEN OUT", "OUT_", True, False),
    ("5 SHUT", "INI_", False, True), ("6 OPEN", "INI_", True, True)]
GLYPHS = dict(zip("0123456789ABCDEFHINOPRSTUM ", (
    "75557 26227 71747 71717 55711 74717 74757 71222 75757 75717 25755 65656 34443 "
    "65556 74647 74644 55755 72227 65555 75557 75744 65655 74717 72222 55557 57755 "
    "00000").split()))


def layout():
    """[(first line, number of lines, band)]. Plain lines separate the bands."""
    top, places = 16, []
    for band in BANDS:
        lines = BAR_LINES if band[3] else STEP_LINES * len(STEPS)
        places.append((top, lines, band))
        top += lines + (2 if band[3] else 3)
    return places


def wide(row):
    """Three glyph pixels, two Mode 2 dots each."""
    return sum(0xC0 >> 2 * bit for bit in range(3) if row & (4 >> bit))


def address(y):
    return (y & 7) * 2048 + (y // 8) * 80


def text(ram, y, column, message, height=2, mode1=False):
    for i, char in enumerate(message):
        for j, row in enumerate(map(int, GLYPHS[char])):
            for line in range(y + j * height, y + (j + 1) * height):
                # Mode 1 draws the same shape in pen 3.
                ram[address(line) + column + i] = (row << 1) * 0x11 if mode1 else wide(row)


def draw():
    ram = bytearray(16384)
    for column, message in ((4, "OUT"), (16, "INI"), (27, "IN R15")):
        text(ram, 1, column, message, 1)
    for top, lines, (label, _, is_open, bar) in layout():
        for y in range(top, top + lines):
            row = address(y)
            ram[row + 16:row + 18] = b"\xff" * 2    # shows if HSYNC drops at C0=9
            ram[row + 27:row + 29] = b"\xff" * 2    # the guide
            if bar:
                ram[row + 29:row + 37] = b"\xff" * 8
            else:
                # Bit 7 of byte 24 is dot -1.
                byte, bit = divmod(8 * 24 + 1 + STEPS[(y - top) // STEP_LINES], 8)
                ram[row + byte] |= 0x80 >> bit
        if bar:
            text(ram, top + 2, 40, label, mode1=is_open)
        else:
            text(ram, top + 12, 40, label)
            for i, step in enumerate(STEPS):
                text(ram, top + STEP_LINES * i, 31 + 3 * (i % 2), f"{step:2}", 1)
    return ram


def rasters():
    """One macro per line: its own cut, then the R2, R3 and mode of the next line."""
    bands = [None] * 201
    for top, lines, band in layout():
        bands[top:top + lines] = [band] * lines
    out = []
    for this, following in zip(bands, bands[1:]):
        r2, r3, mode = 46, 0x8E, 0x8E
        if following:
            _, _, is_open, bar = following
            r2, r3, mode = 9 if is_open else 46, 0x8B if is_open else 0x8C, 0x8D if bar else 0x8E
        out.append(f"    line {this[1] if this else 'NONE'},{r2},{r3},{mode}\n")
    return "".join(out)


def build(output):
    output.mkdir(parents=True, exist_ok=True)
    (output / "plate.bin").write_bytes(draw())
    (output / "digits.bin").write_bytes(b"".join(
        bytes([0, *(wide(int(row)) for row in GLYPHS[char]), 0, 0]) for char in "0123456789ABCDEF"))
    (output / "rasters.inc").write_text(rasters())
    subprocess.run(["sjasmplus", "--nologo", "--msg=war", f"--inc={output}",
                    f"--raw={output / 'GASTOCK.BIN'}", str(SOURCE)], check=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    build(Path(sys.argv[1]))
