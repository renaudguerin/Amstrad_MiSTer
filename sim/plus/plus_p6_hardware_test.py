#!/usr/bin/env python3
"""Replay the standalone P6.CPR on the production Plus motherboard and T80."""

from hashlib import sha256
from pathlib import Path
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
DIAGNOSTICS = ROOT / "scripts/diagnostics"
sys.path.insert(0, str(DIAGNOSTICS))
from plus_batch_probe import decode_vram_text
from plus_hw_probes import font
from plus_hw_probes_sim import build_model

# HARDWARE VERIFIED 6128 Plus, 19 Dec 2026, P6.CPR (C4CPC selector,
# IMG_4539.HEIC) and WALK (IMG_4512.HEIC), both columns in both photos.
# local/captures/hardware-session-2026-12-19/6128-plus/phone/
# HS gives the IRQ count and first 9 us tick over 480 iterations.
# VS gives the three PPI samples at lines 7, 8 and 10.
ROWS = (
    ("HS 15", "01 00C2"),
    ("HS 16", "00 FFFF"),
    ("HS 17", "01 0079"),
    ("VS 0",  "01 0000"),
    ("VS 1",  "01 0101"),
    ("VS 4",  "01 0101"),
    ("VS 7",  "01 0101"),
)
CPR_SHA256 = "6737d68c63b7bf05bd19b8ce185d68ca3b345b260d1cbe4ac62c0e54f38e67f1"


def assemble(out):
    # P6 case of session_probe.py from 9202a2ea. Keep the original
    # synchronisation, normal-geometry restore and two independent runs.
    title = "P6   IRQ COUNT / 9 US TICK    OR    VS AT LINES 7 8 10"
    trials = []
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
    labels = [f'title: db "{title}",0']
    for i, (label, body) in enumerate(trials):
        row = 0xc000 + 80 * (3+i)
        code.append(f"ld hl,label{i} : ld de,{row+4} : call print")
        labels.append(f'label{i}: db "{label}",0')
        for col in (22, 47):
            code.extend([f"ld hl,{row+col} : ld (screen),hl", "call prepare", *body, "call show"])

    out.mkdir(parents=True, exist_ok=True)
    (out / "session_font.inc").write_text("\n".join(font()) + "\n")
    (out / "trials.inc").write_text("".join(f"    {line}\n" for line in code))
    (out / "labels.inc").write_text("\n".join(labels) + "\n")
    raw = out / "program.bin"
    subprocess.run(["sjasmplus", "--nologo", "--msg=war", f"--inc={out}",
                    f"--inc={DIAGNOSTICS}", f"--raw={raw}", DIAGNOSTICS / "session_plus.asm"],
                   cwd=out, check=True)
    payload = b"AMS!cb00" + struct.pack("<I", 16384) + raw.read_bytes().ljust(16384, b"\0")
    image = b"RIFF" + struct.pack("<I", len(payload)) + payload
    if sha256(image).hexdigest() != CPR_SHA256:
        raise ValueError("P6.CPR differs from the photographed cartridge")
    cart = out / "P6.CPR"
    cart.write_bytes(image)
    return cart


def check(vram):
    errors = []
    for row, (label, expected) in enumerate(ROWS, 3):
        fields = decode_vram_text(vram, row, 4, 50).split()
        print(" ".join(fields))
        if fields != f"{label} {expected} {expected}".split():
            errors.append(f"{label} expected {expected} in both columns, got {' '.join(fields)}")
    if decode_vram_text(vram, 23, 5, 4) != "DONE":
        errors.append("P6 did not display DONE")
    for error in errors:
        print("FAIL", error)
    return bool(errors)


def main():
    out = ROOT / "output_files/plus-p6-hardware"
    cart = assemble(out)
    binary = build_model(ROOT / "sim/plus/obj_dir/plus_p6_hardware", None)
    subprocess.run([binary, cart, out / "P6", "200", "--vram"], check=True)
    return check((out / "P6-vram.bin").read_bytes())


if __name__ == "__main__":
    raise SystemExit(main())
