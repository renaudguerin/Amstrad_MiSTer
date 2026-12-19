#!/usr/bin/env python3
"""Compare the P1V3 production T80 screen with the 6128 Plus photograph."""

import argparse
from hashlib import sha256
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
DIAGNOSTICS = ROOT / "scripts/diagnostics"
sys.path.insert(0, str(DIAGNOSTICS))
from plus_hw_probes_sim import build_model

CPR_SHA256 = "f73290a97ec25dcb5c881af4a4275e7bb75dbe078305d5671a355474781d11b0"

# HARDWARE VERIFIED 6128 Plus, R9=7, 19 Dec 2026, P1V3.CPR.
# local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4544.HEIC
# R8, R5, N, possible sample gaps, S1 count, EXTRA followed by NXT.
# The initial field and absolute phases depend on launch timing. Each pass
# must give two anchors with one of the two photographed spacings.
CASES = (
    ("1", "0", "2040", ("1B80", "04C0"), "0081", "7" * 63 + "37"),
    ("1", "8", "2440", ("1440", "1000"), "0091", "1" * 64 + "7"),
    ("3", "0", "1240", ("03C0", "0E80"), "0049", "7" * 63 + "33"),
    ("3", "8", "1640", ("0DC0", "0880"), "0059", "1" * 64 + "3"),
)


def assemble(out):
    out.mkdir(parents=True, exist_ok=True)
    cart = out / "P1V3.CPR"
    subprocess.run(["sjasmplus", "--nologo", "--msg=war", f"--raw={cart}",
                    DIAGNOSTICS / "plus_status2_probe.asm"], check=True)
    if sha256(cart.read_bytes()).hexdigest() != CPR_SHA256:
        raise ValueError("P1V3 cartridge differs from the photographed build")
    return cart


def screen(vram, cart):
    # Pinned CPR layout: 20-byte header, probe at bank offset 002F,
    # loaded at 1000 with the 8-byte glyphs for ASCII 32..90 at 1637.
    font = 20 + 0x2F + (0x1637 - 0x1000)
    image = cart.read_bytes()
    glyphs = {bytes(8): " "}
    for index in range(59):
        start = font + 8 * index
        bitmap = image[start:start + 8]
        if any(bitmap):
            glyphs[bitmap] = chr(index + 32)
    pixels = vram.read_bytes()
    return ["".join(glyphs[pixels[i::2048]] for i in range(y, y + 80)).rstrip()
            for y in range(0, 25 * 80, 80)]


def check(rows):
    if not rows[0].startswith("P1 V3 ") or not rows[22].startswith("DONE "):
        raise ValueError("missing P1 V3 or DONE")
    errors = []
    for i, (r8, r5, n, gaps, count, expected) in enumerate(CASES):
        label = f"R8={r8} R5={r5}"
        start = 2 + 5 * i
        a, b, s1, window = rows[start:start + 4]
        for run, line in zip("AB", (a, b)):
            fields = line.split()
            if (len(fields) != 10 or fields[:5] != [r8, r5, n, run, "0002"]
                    or fields[7] != "FFFF" or fields[8] not in gaps or fields[9] != "OK"
                    or int(fields[6], 16) - int(fields[5], 16) != int(fields[8], 16)):
                errors.append(f"{label} anchors {line}")
        fields = s1.split()
        if (fields[:6] != ["S1", "SEEN", "EXP", count, count, "PHASE"]
                or fields[7:] != ["DRIFT", "0000", "PERIOD", "DIFF", "0000"]):
            errors.append(f"{label} cadence {s1}")
        if window != "OK EXTRA " + expected:
            errors.append(f"{label} expected OK EXTRA {expected}\n{' ' * len(label)} observed {window}")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--binary", type=Path, help="built plus_hw_probes_sim")
    source.add_argument("--vram", type=Path, help="existing P1V3 -vram.bin")
    parser.add_argument("--out", type=Path, default=ROOT / "output_files/plus-status2-hardware")
    args = parser.parse_args()
    cart = assemble(args.out)
    if not args.vram:
        binary = args.binary or build_model(ROOT / "sim/plus/obj_dir/plus_status2_hardware", None)
        subprocess.run([binary, cart, args.out / "rtl", "2500", "--vram"], check=True)
        args.vram = args.out / "rtl-vram.bin"
    rows = screen(args.vram, cart)
    print("\n".join(rows).rstrip())
    errors = check(rows)
    for error in errors:
        print("FAIL", error)
    return bool(errors)


if __name__ == "__main__":
    raise SystemExit(main())
