#!/usr/bin/env python3
"""Build the exact self-contained B20 DMA cartridges used on the original Plus."""
import hashlib
from pathlib import Path
import struct
import subprocess

SOURCE = Path(__file__).resolve().with_name('b20_dma')
IMAGES = {
    'ppr': '8c53245e749cef52b46a82f533d0d6d0e88c9b6c91e11c681d1e718ff7a0c611',
    'pause': '2c06af939c77655c83401b17149af17d0aa4e6da10a36d72570546251735a965',
    'repeat': '6e679e02cae0079705b857d70e8d8bbb90f959b7d7ef61a1ad2f26550e0c34e7',
    'dcsr': 'be9d4bd108ad5efdfa47afd4c9173920822ca257d9e574ac3dfdef432d1ee02f',
    'collide': 'b7ea61f0b31c0328d53467d63033ed7f1e6a4c7789d873936d111893d6381b84',
}


def build(destination, name):
    destination = Path(destination).resolve()
    destination.mkdir(parents=True, exist_ok=True)
    for source, output in ((f'{name}.asm', 'probe.bin'), ('boot.asm', 'bank.bin')):
        subprocess.run(['sjasmplus', '--nologo', '--msg=war', f'--inc={SOURCE}',
                        f'--inc={destination}', f'--raw={output}', str(SOURCE / source)],
                       cwd=destination, check=True)
    bank = (destination / 'bank.bin').read_bytes()
    assert len(bank) <= 0x4000
    payload = b'AMS!cb00' + struct.pack('<I', 0x4000) + bank.ljust(0x4000, b'\0')
    image = b'RIFF' + struct.pack('<I', len(payload)) + payload
    if hashlib.sha256(image).hexdigest() != IMAGES[name]:
        raise RuntimeError(f'B20{name.upper()} differs from the photographed cartridge')
    cpr = destination / f'B20{name.upper()}.CPR'
    cpr.write_bytes(image)
    return cpr
