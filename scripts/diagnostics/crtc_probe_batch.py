#!/usr/bin/env python3
"""Build the CRTC probe batch disk. RUN"C on a CPC starts it.

Requires sjasmplus. The values that the program compares with are in
crtc_probe_predictions.inc. --predict A B writes that file from two complete
classic_crtc_probe_batch_tests runs, given as A0,A1 and B0,B1 (CRTC 0 and CRTC 1).
"""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess

from classic_b25 import disk
from plus_hw_probes import font

HERE = Path(__file__).resolve().parent
PREDICTIONS = HERE / 'crtc_probe_predictions.inc'


def predict(a, b):
    """Write the version A and version B values of every trial, in disk order."""
    def results(path):
        lines = [line.split() for line in Path(path).read_text().splitlines()]
        return [line[1:3] for line in lines if line and line[0].isdigit()]
    out = []
    for crtc, (first, second) in enumerate(zip(a.split(','), b.split(','))):
        first, second = results(first), results(second)
        assert first and len(first) == len(second)
        out.append(f'predictions{crtc}:')
        for n, (x, y) in enumerate(zip(first, second)):
            out.append(f'    dw 0x{x[0]},0x{x[1]}, 0x{y[0]},0x{y[1]} ; {n}')
    PREDICTIONS.write_text('\n'.join(out) + '\n')


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    (out / 'session_font.inc').write_text('\n'.join(font()) + '\n')
    raw = out / 'C.BIN'
    subprocess.run([shutil.which('sjasmplus') or 'sjasmplus', '--nologo', '--msg=war', f'--inc={out}',
                    f'--raw={raw}', f'--sym={out / "C.sym"}', str(HERE / 'crtc_probe_batch.asm')], check=True)
    image = disk(raw.read_bytes(), b'C       BIN', b'CRTC probes')
    (out / 'CRTCPROB.DSK').write_bytes(image)
    for name in ('C.BIN', 'CRTCPROB.DSK'):
        print(hashlib.sha256((out / name).read_bytes()).hexdigest() + '  ' + name)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    parser.add_argument('--predict', nargs=2, metavar=('A', 'B'))
    args = parser.parse_args()
    if args.predict:
        predict(*args.predict)
    build(args.output.resolve())
