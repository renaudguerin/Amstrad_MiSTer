#!/usr/bin/env python3
"""Rebuild the Gate Array screens photographed on a CPC 464 and a CPC 664 in December 2026.

    python3 scripts/diagnostics/ga_464.py OUTPUT_DIRECTORY

Writes B40.BIN, B40D.BIN, B40P.BIN and OUTI.BIN, the programs of the original
disks, for sim/classic_ga_464_test.cpp. ga_464.sha256 holds the digests of the
programs that ran on the machines. Requires sjasmplus.

Each screen has 13 bands of 14 lines. Band labels read source>destination mode,
then the bytes under test. On every line the picture bytes AA FF 66 pass behind
the extra HSYNC, the fifth byte crosses the mode change and the sixth follows it.
OUTI stays in Mode 2. Its labels say how the extra HSYNC ends.
"""
import subprocess
import sys
from pathlib import Path

SOURCE = Path(__file__).resolve().with_name("ga_464.asm")
DARK, WHITE, BLACK = 0x44, 0x4B, 0x54

# How the extra HSYNC ends, as numbered in ga_464.asm.
END, SAME, CUT, JIT = range(4)
# (end, source mode, destination mode, fifth byte, sixth byte)
B40 = [(END, 3, 2, byte, 0) for byte in (0x08, 0x80, 0x00)] + [
    (end, src, dst, 0x55, 0x80 if src == dst else 0)
    for end in (END, JIT) for src, dst in ((2, 0), (2, 1), (2, 3), (2, 2), (1, 0))]
B40D = [(END, *band, 0) for band in (
    (3, 3, 0x80), (3, 2, 0x08), (3, 2, 0x80), (3, 2, 0x88), (3, 2, 0x00), (3, 2, 0x40),
    (1, 2, 0x40), (2, 2, 0x08), (2, 2, 0x04), (2, 0, 0x10), (2, 0, 0x08))] + [
    (JIT, 2, 2, 0x00, 0x80), (JIT, 2, 2, 0x00, 0x40)]
B40P = [(END, src, 2, byte, 0) for src, byte in (
    (2, 0x08), (3, 0x40), (3, 0x04), (3, 0x00), (3, 0x0C), (1, 0x20), (1, 0x02),
    (1, 0x06), (0, 0x40), (0, 0x04), (0, 0x01), (0, 0x10), (0, 0x00))]
OUTI = [(end, 2, 2, fifth, sixth) for end, fifth, sixth in (
    (END, 0x08, 0), (CUT, 0x08, 0), (SAME, 0x08, 0), (CUT, 0x04, 0), (END, 0x04, 0),
    (SAME, 0x04, 0), (CUT, 0x10, 0), (SAME, 0x10, 0), (JIT, 0, 0x80), (JIT, 0, 0x40),
    (SAME, 0x08, 0), (CUT, 0x08, 0), (CUT, 0, 0))]
# OUTI only. Lower case picks the narrow N and the square A of GLYPHS.
OUTI_LABEL = ["EnD", "SaME", "OUTI", "OUT"]
# B40P only. T: decides the pen timing. L, D: lit and dark controls.
B40P_CLASS = "LLTDTLTTLTTTD"
# B40 only. Pens drawn beside each band for a 40010 and for the early figures.
B40_KEY = ["2 1", "1 0", "0 0", "5 A", "10 23", "1 2", "01 01", "0 8", "5 A", "0 3",
           "1 2", "1 1", "0 8"]


def inks(lit):
    return bytes(lit.get(pen, DARK) for pen in range(16)) + bytes([BLACK])


PALETTES = {
    "B40": inks({1: WHITE, 2: 0x4C, 3: 0x52, 5: 0x4A, 8: 0x53, 10: 0x4D}),
    "B40D": inks({1: WHITE}),
    "B40P": inks({1: WHITE, 2: WHITE, 4: WHITE, 8: WHITE}),
    "OUTI": inks({1: WHITE}),
}
GLYPHS = dict(zip("0123456789ABGJNR>/ -CDLPTEIMOSUan", (
    "75557 26227 71747 71717 55711 74717 74757 71222 75757 75717 25755 65656 74557 "
    "11152 57775 65655 42124 11244 00000 00700 74447 65556 44447 75744 72222 "
    "74647 72227 57755 75557 74717 55557 75755 65555").split()))
PIXELS = (2, 4, 8, 2)   # per byte
REPEAT = (1, 2, 4, 1)   # horizontal repeat, so that every mode draws the same width


class Plate:
    def __init__(self):
        self.ram = bytearray(16384)

    @staticmethod
    def row(y):
        return (y & 7) * 2048 + (y // 8) * 80

    def put(self, y, x, mode, pen):
        byte, dot = divmod(x, PIXELS[mode])
        for plane, bit in enumerate((7, 3, 5, 1)[:(4, 2, 1, 2)[mode]]):
            if pen >> plane & 1:
                self.ram[self.row(y) + byte] |= 1 << (bit - dot)

    def bar(self, y, x, width, mode, pen):
        for dot in range(x * REPEAT[mode], (x + width) * REPEAT[mode]):
            self.put(y, dot, mode, pen)

    def text(self, y, x, mode, message):
        for i, char in enumerate(message):
            rows = (17, 25, 21, 19, 17) if char == "N" else map(int, GLYPHS[char])
            width = 5 if char == "N" else 3
            for j, row in enumerate(rows):
                for k in range(width):
                    if row >> (width - 1 - k) & 1:
                        for dy in (0, 1):
                            self.bar(y + 2 * j + dy, x + 4 * i + k, 1, mode, 1)


def draw(name, bands):
    plate = Plate()
    plate.text(3, 4, 0, name)
    if name == "B40":
        for i, pen in enumerate((0, 1, 2, 3, 5, 8, 10)):
            plate.text(3, 22 + 8 * i, 0, "012358A"[i])
            for y in range(3, 13):
                plate.bar(y, 26 + 8 * i, 3, 0, pen)
        plate.text(3, 105, 0, "10")
        plate.text(3, 132, 0, "7/8")
    elif name != "OUTI":
        plate.text(3, 108, 0, "A B" if name == "B40D" else "5")
    for i, (end, src, dst, fifth, sixth) in enumerate(bands):
        top = 16 + 14 * i
        kind = "J" if end == JIT else "N"
        if name == "B40":
            plate.text(top + 2, 4, src, f"{kind} {src}>{dst} {fifth:02X}")
        elif name == "B40D":
            plate.text(top + 2, 4, src, f"{i + 1:02}  {kind} {src}>{dst}")
            plate.text(top + 2, 105, dst, f"{fifth:02X} {sixth:02X}  {i + 1:02}")
        elif name == "OUTI":
            plate.text(top + 2, 4, src, f"{i + 1:02} {OUTI_LABEL[end]}")
            plate.text(top + 2, 105, dst, f"{fifth:02X} {sixth:02X}  {i + 1:02}")
        else:
            plate.text(top + 2, 4, src, f"{i + 1:02}  {src}>{dst}")
            plate.text(top + 2, 105, dst, f"{fifth:02X}  {B40P_CLASS[i]}  {i + 1:02}")
        for y in range(top, top + 14):
            q = plate.row(y)
            plate.bar(y, 67, 11, src, 1)
            plate.ram[q + 39:q + 44] = bytes((0xAA, 0xFF, 0x66, fifth, sixth))
            plate.bar(y, 92, 3, dst, 1)     # the wide white guide
            if top < y < top + 13:
                plate.bar(y, 97, 1, dst, 1)
            else:
                plate.bar(y, 42, 18, src, 1)
                plate.bar(y, 104, 48, dst, 1)
        if name == "B40":
            for x, label in zip((106, 134), B40_KEY[i].split()):
                plate.text(top + 2, x, dst, label)
                for y in range(top + 2, top + 12):
                    for j, pen in enumerate(int(digit, 16) for digit in label):
                        # Mode 2 has two pens, so 3>2 draws its key in Mode 3.
                        if src == 3:
                            plate.bar(y, 43 if x == 106 else 53, 7, src, pen)
                        else:
                            plate.bar(y, x + 9 + 4 * j, 4, dst, pen)
    return plate.ram


def build(name, bands, output):
    work = output / name
    work.mkdir(parents=True, exist_ok=True)
    lines = [band for band in bands for _ in range(14)]
    # The last macro prepares a line that no band shows. Keep its original bytes.
    following = lines[1:] + [(END, 0, 2 if name == "B40P" else 0, 0, 0)]
    (work / "lines.inc").write_text("".join(
        f"    line {end},{dst},{src}\n" for (end, *_), (_, src, dst, *_) in zip(lines, following)))
    (work / "palette.bin").write_bytes(PALETTES[name])
    (work / "plate.bin").write_bytes(draw(name, bands))
    first = 0x8C8C + 256 * bands[0][2] + bands[0][1]
    subprocess.run(["sjasmplus", "--nologo", "--msg=war", f"--inc={work}", f"-DFIRST={first}",
                    *(["-DOUTI_SCREEN"] if name == "OUTI" else []),
                    f"--raw={output / (name + '.BIN')}", str(SOURCE)], check=True)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    for screen, bands in (("B40", B40), ("B40D", B40D), ("B40P", B40P), ("OUTI", OUTI)):
        build(screen, bands, Path(sys.argv[1]))
