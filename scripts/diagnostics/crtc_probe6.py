#!/usr/bin/env python3
"""Build the sixth CPC probe disk with sjasmplus. RUN"P6 starts it."""
import argparse
from pathlib import Path
import subprocess

from classic_b25 import disk
from plus_hw_probes import font

HERE = Path(__file__).resolve().parent


def build(out, number, label):
    out.mkdir(parents=True, exist_ok=True)
    (out / 'session_font.inc').write_text('\n'.join(font()) + '\n')
    raw = out / f'P{number}.BIN'
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', f'--inc={out}', f'--inc={HERE}', f'--raw={raw}',
                    f'--sym={out / f"P{number}.sym"}', str(HERE / f'crtc_probe{number}.asm')], check=True)
    (out / f'PROBE{number}.DSK').write_bytes(disk(raw.read_bytes(), b'P%d      BIN' % number, label))


def main(number, label, description):
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument('output', type=Path)
    build(parser.parse_args().output.resolve(), number, label)


if __name__ == '__main__':
    main(6, b'PROBE6 D10', __doc__)
