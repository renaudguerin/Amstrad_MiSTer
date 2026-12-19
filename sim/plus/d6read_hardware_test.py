#!/usr/bin/env python3
"""Rebuild D6READ V1 and check its Mode 2 screen on the production T80."""

import argparse
from hashlib import sha256
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
DIAGNOSTICS = ROOT / "scripts/diagnostics"
sys.path.insert(0, str(DIAGNOSTICS))
from plus_hw_probes import font, text
from plus_hw_probes_sim import build_model

CPR_SHA256 = "d4312f4e8ce3af6b0085dbb40b66534c6c8318c802f0a41d08890ede7633f474"

# HARDWARE VERIFIED: 6128 Plus, D6READ V1, 19 Dec 2026, both launches.
# local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4514.HEIC
# and IMG_4541.HEIC. Both HI and all eight ALIAS cells equal DATA in
# each row. DF and FF both show the last column below. All VAR masks are 00.
# CW, OUT, DATA, IN, LO are the original cartridge inputs.
ROWS = """
9B F6  0A ED78 00 78
9B F6  05 ED78 00 78
82 F6  00 ED78 00 78
82 F6  0F ED78 00 78
82 F6  0A ED50 00 50
82 F6  05 ED50 00 50
82 F6  0A DB00 00 00
82 F6  05 DBA5 A5 A5
82 F6  0A EDA2 00 A2
82 F6  05 ED78 A5 78
82 D6  05 ED78 00 78
82 D6  0A ED78 00 78
82 R15 A5 ED78 00 78
82 R15 5A ED50 00 50
""".strip().splitlines()


def assemble(out):
    labels = [
        (0, 2, "D6READ V1   CPC PLUS   PPI C AND CRTC R15   A13 ALIAS READBACK"),
        (1, 2, "HEX   DI   8 TRIALS PER ROW   ASIC LOCKED DURING TEST   NO EXPANSION"),
        (3, 2, "CW  OUT DATA  IN    LO   HI      ALIAS X8                  HI   DF FF  VAR"),
    ]
    footer = [
        (19, 2, "PPI HI=F6 ALIAS=D6   R15 HI=BF ALIAS=9F   LO=LOW PORT BYTE"),
        (20, 2, "READ ORDER HI ALIAS HI DF FF   DF=ROM SELECT   FF=NO INTERNAL SELECT"),
        (21, 2, "HI DF FF SHOW FIRST TRIAL. VAR BITS 0-4 MARK CHANGES IN READ ORDER."),
        (22, 2, "ED78=A   ED50=D   DBNN=IMMEDIATE   EDA2=INI   CW=PPI CONTROL"),
        (23, 2, "D6 OUT ALSO SELECTS ROM. BOTH ROMS DISABLED. ALL CODE RUNS IN RAM."),
    ]
    asm = ["measure:", "    ld hl,0xA000"]

    def write(port, value):
        asm.append(f"    ld bc,0x{port}00 : ld a,0x{value} : out (c),a")

    for n, row in enumerate(ROWS):
        cw, dest, data, op, lo, _ = row.split()
        labels.append((4 + n, 2, f"{cw}  {dest:3}  {data}    {op}  {lo}"))
        write("F7", cw)
        if dest == "D6":
            write("F6", f"{int(data, 16) ^ 15:02X}")  # expose a lost alias write
        if dest == "R15":
            write("BC", "0F")
            write("BD", data)
        else:
            write(dest, data)
        if n == 0:
            for value in range(0x10, 0x18):
                write("DF", f"{value:02X}")
        asm += ["    ld e,8", f"trial{n}:"]
        hi, alias = ("BF", "9F") if dest == "R15" else ("F6", "D6")
        for port in (hi, alias, hi, "DF", "FF"):
            if op.startswith("DB"):
                asm.append(f"    ld a,0x{port} : in a,(0x{lo})")
            else:
                asm.append(f"    ld bc,0x{port}{lo}")
                if op == "EDA2":
                    asm.append("    ini")
                    continue
                asm.append("    in a,(c)" if op == "ED78" else "    in d,(c) : ld a,d")
            asm.append("    ld (hl),a : inc hl")
        asm.append(f"    dec e : jp nz,trial{n}")

    asm += ["    ret", "render:"]
    for n in range(len(ROWS)):
        base = 0xA000 + n * 40
        addr = 0xC000 + (4 + n) * 80
        for j, col in [(0, 27), *((1 + 5*i, 34 + 3*i) for i in range(8)), (2, 61), (3, 66), (4, 69)]:
            asm.append(f"    ld a,(0x{base+j:04X}) : ld de,0x{addr+col:04X} : call print_hex")
        asm.append(f"    ld ix,0x{base:04X} : call variation : ld de,0x{addr+73:04X} : call print_hex")
    asm += ["    ret", "labels:"] + text(labels + footer) + ["    db 255", "done:"]
    asm += text([(0, 69, "DONE")], invert=True) + ["    db 255", "font:"] + font()

    out.mkdir(parents=True, exist_ok=True)
    (out / "d6read.inc").write_text("\n".join(asm) + "\n")
    cart = out / "D6READ.CPR"
    subprocess.run(["sjasmplus", "--nologo", "--msg=war", f"--inc={out}", f"--raw={cart}",
                    DIAGNOSTICS / "d6read.asm"], check=True)
    if sha256(cart.read_bytes()).hexdigest() != CPR_SHA256:
        raise ValueError("D6READ.CPR differs from the photographed cartridge")
    return cart


def check(cart, vram):
    # Pinned CPR has a 20-byte header and the ASCII font at guest 8ECD.
    image = cart.read_bytes()
    glyphs = {bytes(8): " "}
    for code in range(33, 91):
        offset = 20 + (0x8ECD - 0x8000) + (code - 32) * 8
        bitmap = image[offset:offset + 8]
        if any(bitmap):
            glyphs[bitmap] = glyphs[bytes(b ^ 255 for b in bitmap)] = chr(code)

    pixels = vram.read_bytes()

    def line(y):
        return "".join(glyphs[pixels[i::2048]] for i in range(y * 80, y * 80 + 80))

    if not line(0).strip().endswith("DONE"):
        raise ValueError("D6READ did not finish")
    failures = 0
    for n, row in enumerate(ROWS):
        *inputs, control = row.split()
        expected = inputs + [inputs[2]] * 10 + [control, control, "00"]
        actual = line(4 + n).split()
        if actual != expected:
            print("FAIL expected", *expected)
            print("     observed", *actual)
            failures += 1
    print(f"D6READ: {len(ROWS) - failures}/{len(ROWS)} rows match IMG_4514 and IMG_4541")
    return bool(failures)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vram", type=Path, help="check a saved D6READ screen")
    args = parser.parse_args()
    out = ROOT / "output_files/d6read"
    cart = assemble(out)
    if not args.vram:
        binary = build_model(ROOT / "sim/plus/obj_dir/d6read", None)
        subprocess.run([binary, cart, out / "D6READ", "65", "--vram"], check=True)
    raise SystemExit(check(cart, args.vram or out / "D6READ-vram.bin"))
