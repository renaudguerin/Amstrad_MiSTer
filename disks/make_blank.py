#!/usr/bin/env python3
"""Write the blank disk images in this folder.

MiSTer cannot enlarge a mounted image, and FORMAT TRACK can only use the space that
the image gives a track. Each block here holds more than a real track does (6250
bytes), so any layout that fits on a disk fits in it.
"""

from pathlib import Path

PAGES = 26  # of 256 bytes: the Track-Info and 6400 bytes of sectors
AMSDOS_ORDER = (0xC1, 0xC6, 0xC2, 0xC7, 0xC3, 0xC8, 0xC4, 0xC9, 0xC5)


def track_block(cylinder, head, sector_ids):
    info = bytearray(256)
    info[:12] = b"Track-Info\r\n"
    info[0x10:0x18] = bytes([cylinder, head, 0, 0, 2, len(sector_ids), 0x4E, 0xE5])
    for i, r in enumerate(sector_ids):
        info[0x18 + 8 * i:0x20 + 8 * i] = bytes([cylinder, head, r, 2, 0, 0, 0, 2])  # 512 bytes
    return bytes(info) + b"\xe5" * (512 * len(sector_ids)) + bytes((PAGES - 1) * 256 - 512 * len(sector_ids))


def image(cylinders, heads, formatted):
    info = bytearray(256)
    info[:34] = b"EXTENDED CPC DSK File\r\nDisk-Info\r\n"
    info[0x22:0x30] = b"Amstrad MiSTer"
    info[0x30:0x32] = bytes([cylinders, heads])
    info[0x34:0x34 + cylinders * heads] = bytes([PAGES]) * (cylinders * heads)
    return bytes(info) + b"".join(
        track_block(c, h, AMSDOS_ORDER if c < formatted else ()) for c in range(cylinders) for h in range(heads))


if __name__ == "__main__":
    folder = Path(__file__).parent
    (folder / "blank-3-inch.dsk").write_bytes(image(42, 1, 40))
    (folder / "blank-80-tracks.dsk").write_bytes(image(80, 2, 0))
