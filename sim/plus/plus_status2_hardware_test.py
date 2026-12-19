#!/usr/bin/env python3
"""Replay the photographed 6128 Plus STATUS2 cartridges on production T80."""

import argparse
from hashlib import sha256
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
DIAGNOSTICS = ROOT / "scripts/diagnostics"
sys.path.insert(0, str(DIAGNOSTICS))
from plus_hw_probes_sim import build_model

CPR_SHA256 = {
    "P1V3": "f73290a97ec25dcb5c881af4a4275e7bb75dbe078305d5671a355474781d11b0",
    "P1R96": "edd093262c7c326bd2b22651a7f1515d589aa2bb2a6c58c18abecd856c5d131d",
    "P1SWEEP": "44c54bc07458bc604a2733c7c40d559f8887e89dc8802cefdefa51b7d9b0f692",
}

# HARDWARE VERIFIED 6128 Plus, R9=7, 19 Dec 2026, P1V3.CPR.
# local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4544.HEIC
# R8, R5, N, possible sample gaps, S1 count, EXTRA followed by NXT.
# The initial field and absolute phases depend on launch timing. Each pass
# must give two anchors at one of the two possible spacings.
V3 = (
    ("1", "0", "2040", ("1B80", "04C0"), "0081", "7" * 63 + "37"),
    ("1", "8", "2440", ("1440", "1000"), "0091", "1" * 64 + "7"),
    ("3", "0", "1240", ("03C0", "0E80"), "0049", "7" * 63 + "33"),
    ("3", "8", "1640", ("0DC0", "0880"), "0059", "1" * 64 + "3"),
)


# HARDWARE VERIFIED 6128 Plus, R9=6, 19 Dec 2026, P1R96.CPR.
# local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4546.HEIC
# The two R8=3 runs saw the same gap. The complementary gap is N - GAP.
R96 = (
    ("1", "0", "1C40", ("19C0", "0280"), "0071", "7" * 63 + "37"),
    ("1", "1", "1CC0", ("0B00", "11C0"), "0073", "3" * 64 + "7"),
    ("3", "0", "1040", ("0540", "0B00"), "0041", "7" * 63 + "33"),
    ("3", "1", "10C0", ("0080", "1040"), "0043", "3" * 65),
)

# HARDWARE VERIFIED 6128 Plus, R8=1, 19 Dec 2026, P1SWEEP.CPR.
# local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4547.HEIC
# R9, R5 labels in screen order, digit at C0=0..62 for each row.
# Only the two 7 rows change at C0=63. Every NXT reads 7.
SWEEP = (
    ("3", "2345",      "3111"),
    ("6", "012456789", "733331111"),
    ("7", "012456789", "733333111"),
)


def assemble(out, name):
    out.mkdir(parents=True, exist_ok=True)
    cart = out / f"{name}.CPR"
    subprocess.run(["sjasmplus", "--nologo", "--msg=war", f"-D{name}", f"--raw={cart}",
                    DIAGNOSTICS / "plus_status2_probe.asm"], check=True)
    if sha256(cart.read_bytes()).hexdigest() != CPR_SHA256[name]:
        raise ValueError(f"{name} cartridge differs from the photographed build")
    return cart


def screen(vram, cart):
    # Pinned CPR layout: 20-byte header, probe at bank offset 002F,
    # loaded at 1000. The longer case table moves the ASCII 32..90 font.
    font_address = 0x1769 if cart.stem == "P1SWEEP" else 0x1637
    font = 20 + 0x2F + (font_address - 0x1000)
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


def check_sweep(rows):
    if not rows[0].startswith("P1 SWEEP   R8 1 ") or not rows[24].startswith("DONE "):
        raise ValueError("missing P1 SWEEP or DONE")
    errors = []
    lines = iter(rows[2:24])
    for r9, labels, digits in SWEEP:
        for r5, digit in zip(labels, digits, strict=True):
            window = "7" * 63 + "37" if digit == "7" else digit * 64 + "7"
            expected = f"{r9}  {r5}  OK {window}"
            actual = next(lines)
            if actual != expected:
                errors.append(f"expected {expected}\n         observed {actual}")
    return errors


def check(rows, name):
    if name == "P1SWEEP":
        return check_sweep(rows)
    title, cases = ("P1 V3 ", V3) if name == "P1V3" else ("P1 R9 6 ", R96)
    if not rows[0].startswith(title) or not rows[22].startswith("DONE "):
        raise ValueError(f"missing {title}or DONE")
    errors = []
    for i, (r8, r5, n, gaps, count, expected) in enumerate(cases):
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
    source.add_argument("--vram", type=Path, help="decode an existing --case screen")
    parser.add_argument("--case", choices=CPR_SHA256, help="run a single photographed cartridge")
    parser.add_argument("--out", type=Path, default=ROOT / "output_files/plus-status2-hardware")
    args = parser.parse_args()
    if args.vram and not args.case:
        parser.error("--vram needs --case")
    if not args.vram:
        binary = args.binary or build_model(ROOT / "sim/plus/obj_dir/plus_status2_hardware", None)
    errors = []
    for name in [args.case] if args.case else CPR_SHA256:
        cart = assemble(args.out, name)
        prefix = args.out / name
        if not args.vram:
            frames = "15000" if name == "P1SWEEP" else "2500"
            subprocess.run([binary, cart, prefix, frames, "--vram"], check=True)
        rows = screen(args.vram or Path(f"{prefix}-vram.bin"), cart)
        print("\n".join(rows).rstrip())
        errors.extend(f"{name} {err}" for err in check(rows, name))
    for error in errors:
        print("FAIL", error)
    return bool(errors)


if __name__ == "__main__":
    raise SystemExit(main())
