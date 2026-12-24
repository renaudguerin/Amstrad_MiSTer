#!/usr/bin/env python3
"""Build the sixth CPC probe disk with sjasmplus. RUN"P6 starts it."""
import argparse
from pathlib import Path
import subprocess

from classic_b25 import disk
from plus_hw_probes import font

HERE = Path(__file__).resolve().parent


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    (out / 'session_font.inc').write_text('\n'.join(font()) + '\n')
    raw = out / 'P6.BIN'
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', f'--inc={out}', f'--inc={HERE}', f'--raw={raw}',
                    f'--sym={out / "P6.sym"}', str(HERE / 'crtc_probe6.asm')], check=True)
    (out / 'PROBE6.DSK').write_bytes(disk(raw.read_bytes(), b'P6      BIN', b'PROBE6 D10'))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    build(parser.parse_args().output.resolve())
