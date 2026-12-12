"""Rebuild the stock L36X.BIN in memory and enter at &1000 via a 64K v2 SNA.

Original L36X.dsk SHA-256
56fb1f32be5bec1053265231ad23320c6961e567308ee5e6bc06ad753917cfa6
Technical information sourced from the Amstrad CPC CRTC Compendium by
Longshot (CC BY-NC-ND 4.0), FR v1.11 §§9.3.4.2–4 pp56–68, §14.5.4 pp140–142.
"""
import hashlib
import sys

GUEST_SHA256 = "8a6f48bf56a743a0692233f6e41eab759815c7c8623ffe02579c0f0b1e0e2d85"
CRTC = bytes([63, 40, 46, 0x8e, 38, 0, 25, 30, 0, 7, 0, 0, 48, 0])
BANDS = ["A"] * 9 + ["EQ", "EQ", "AFT", "AFT", "JIT", "JIT"] + ["B"] * 6 + ["PRE", "IN"]
MARKERS = bytes.fromhex("08 00 02 0a 0a 02 00 08 01 08 02 08 02 01 02 40 04 44 44 04 40 40 40")


def modes(name):
    return (1 if name == "B" else 2, 2 if name in ("B", "EQ") else 0)


def program():
    # Original Z80, including its interrupt alignment and unrolled raster code.
    op = bytes.fromhex
    code = bytearray.fromhex(
        "f3 31 f0 bf ed56 017efa af ed79 "  # DI, SP, IM 1, motor off
        "018c7f ed49 0ec0 ed49 0182f7 ed49 "  # GA, RAM, PPI
        "3ec3 323800 216f10 223900 "  # &38: JP raster
        "0100bc 214b3b ed49 04 7e ed79 05 23 0c 79 fe0e 20f2 "  # R0..R13
        "01007f 21593b ed49 7e ed79 23 0c 79 fe11 20f4 "  # palette
        "216a3b 1100c0 010040 edb0 "  # LDIR bitmap to &c000
        "31f0bf 06f5 ed78 1f 38fb ed78 1f 30fb "  # &1056: wait VSYNC
        "019c7f ed49 fb 76 c35610 f3")  # reset IRQ, EI, HALT, JP &1056, raster: DI
    code += bytes(2140)
    code += op("067f 118e8c ed59 d9 0102bd 112e03 218e82 3e14 05 ed49 04")
    lines = [name for name in BANDS for _ in range(8)]
    for name, following in zip(lines, lines[1:] + ["A"]):
        src, dst = modes(following)
        late = name in ("AFT", "IN")
        code += op("ed79 05 ed51 04")  # R2=20, select R3
        code += op("ed69" if name == "JIT" else "ed61")  # width 14 or H
        if late:
            code += bytes(8)
        code += op("d9 ed51 d9")  # EXX, OUT (C),D, EXX
        if not late:
            code += bytes(3) + (op("ed61") if name == "JIT" else bytes(4))
        code += op("ed69 05 ed49 04 ed59 d9 11")  # restore width 14, R2=46
        code += bytes([0x8c + src, 0x8c + dst]) + op("ed59 d9")
        if following == "B" and name != "B":
            code += op("d9 0e02 ed49 0e4b ed49 d9")  # pen 2 white
        elif following == "PRE" and name != "PRE":
            code += op("2683") + bytes(12)  # H=width 3
        else:
            code += bytes(14 - late)
    code += op("01027f ed49 0e54 ed49 c35610")  # pen 2 black, JP &1056
    return code + CRTC + bytes(0x4b if i in (1, 4, 15) else 0x54 for i in range(17))


def bitmap():
    # Reproduce the labels too. Coordinates are in Mode 0 pixels except
    # for the thin resolution guide and wide, whole-byte PRE/IN lettering.
    ram = bytearray(16384)
    glyph = dict(zip("0123456789ABGJR> LSDPTXEIHFQ",
                     "75557 26227 71747 71717 55711 74717 74757 71222 75757 75717 "
                     "25755 65656 74557 11152 65655 42124 00000 44447 74717 65556 "
                     "75744 72222 55255 74747 72227 55755 74644 75573".split()))
    glyph["N"] = (17, 25, 21, 19, 17)

    def base(y):
        return (y & 7) * 2048 + (y // 8) * 80

    def bar(y, x, width, mode):
        # Pen 1 occupies the high 2/4/8 bits of each byte in modes 0/1/2.
        for pixel in range(x << mode, (x + width) << mode):
            q, bit = divmod(pixel, 2 << mode)
            ram[base(y) + q] |= 0x80 >> bit

    def text(y, x, mode, label, scale=1, wide=False):
        for c in label:
            width = 5 if c == "N" else 3
            for j, row in enumerate(glyph[c]):
                for k in range(width):
                    if int(row) & (1 << (width - k - 1)):
                        for dy in range(scale):
                            line = y + j * scale + dy
                            if wide:
                                ram[base(line) + x // 2 + k] = 255
                            else:
                                bar(line, x + k, 1, mode)
            x += (width + 1) * (2 if wide else 1)

    for x, label in [(5, "L36X   GA"), (66, "36"), (83, ">"), (108, "ID  TEST HEX")]:
        text(3, x, 0, label, scale=2)
    for i, (name, marker) in enumerate(zip(BANDS, MARKERS), 1):
        top = 8 + 8 * i
        src, req = modes(name)
        dst = 2 if name == "AFT" else req
        wide = name in ("PRE", "IN")
        text(top + 1, 5, src, f"{i:02}")
        text(top + 1, 18, src, f"{src}>{req}")
        text(top + 1, 34, src, name)
        text(top + 1, 108, dst, f"{i:02}", wide=wide)
        if not wide:
            text(top + 1, 124, dst, name)
        text(top + 1, 138 if wide else 144, dst, f"{marker:02X}", wide=wide)
        for y in range(top, top + 8):
            q = base(y)
            edge = y in (top, top + 7)
            ram[q + 29] = 0x80
            bar(y, 66, 11, src)
            if edge:
                bar(y, 47, 5, src)
            if wide:
                ram[q + 44] = marker
                ram[q + 46:q + 48] = b"\xff\xff"
                ram[q + (51 if edge else 49)] = 255
            else:
                ram[q + 42] = marker
                bar(y, 92, 3, dst)
                bar(y, 101 if edge else 97, 3 if edge else 1, dst)
    return ram


if __name__ == "__main__":
    guest = program() + bitmap()
    if hashlib.sha256(guest).hexdigest() != GUEST_SHA256:
        sys.exit("L36X guest differs from original AMSDOS payload")
    sna = bytearray(0x10100)
    sna[:8] = b"MV - SNA"
    sna[0x10] = 2
    sna[0x21:0x26] = bytes.fromhex("f0 bf 00 10 01")  # SP, PC, IM
    sna[0x40:0x43] = bytes([0x8d, 0, 2])
    sna[0x43:0x43 + len(CRTC)] = CRTC
    sna[0x59], sna[0x6b], sna[0x6d] = 0x82, 64, 1
    sna[0x1100:0x1100 + len(guest)] = guest
    sys.stdout.buffer.write(sna)
