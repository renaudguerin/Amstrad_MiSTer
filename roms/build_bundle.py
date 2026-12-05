#!/usr/bin/env python3
"""Build classic CPC boot bundles.

Single language (160 KiB, one country firmware):
    build_bundle.py SOURCE_DIR LANG OUTPUT
    SOURCE_DIR holds OS_<model>_<lang>.rom and BASIC_<model>_<lang>.rom images
    (for example AmSpirit's ROM directory); AMSDOS and Multiface 2 come from
    the first ten pages of --base.

Multi-language (448 KiB, the core's built-in Firmware language option):
    build_bundle.py multi EN.rom FR.rom ES.rom DA.rom OUTPUT
    Each input is a 160 KiB single-language bundle. The output is the English
    bundle's ten pages followed by the OS and BASIC pages of the 6128, 664 and
    464 for French, Spanish and Danish (six pages per language).
"""

import argparse
import sys
from pathlib import Path

PAGE_SIZE = 16 * 1024
BUNDLE_PAGES = 10
LANGUAGES = {"en": "EN", "fr": "FR", "es": "SP", "da": "DA"}
# First page of each model's OS/BASIC pair in a ten-page bundle.
MODEL_OFFSETS = {"6128": 0, "664": 4, "464": 8}


def read_image(path: Path, size: int) -> bytes:
    image = path.read_bytes()
    if len(image) != size:
        raise ValueError(f"{path} has {len(image)} bytes, expected {size}")
    return image


def read_base(path: Path) -> bytes:
    """Ten-page English base; a multi-language bundle also qualifies."""
    image = path.read_bytes()
    if len(image) < BUNDLE_PAGES * PAGE_SIZE or len(image) % PAGE_SIZE:
        raise ValueError(f"{path} has {len(image)} bytes, expected a boot bundle")
    return image[:BUNDLE_PAGES * PAGE_SIZE]


def write_new(path: Path, data: bytes) -> None:
    with path.open("xb") as output_file:
        output_file.write(data)


def single(argv) -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("source", type=Path, help="directory of OS_<model>_<lang>.rom and BASIC_<model>_<lang>.rom images")
    parser.add_argument("language", choices=LANGUAGES)
    parser.add_argument("output", type=Path, help="new .rom file")
    parser.add_argument("--base", type=Path, default=Path(__file__).with_name("boot.rom"),
                        help="existing bundle that supplies AMSDOS and Multiface 2")
    args = parser.parse_args(argv)
    try:
        bundle = bytearray(read_base(args.base))
        suffix = LANGUAGES[args.language]
        for model, offset in MODEL_OFFSETS.items():
            start = offset * PAGE_SIZE
            os_rom = read_image(args.source / f"OS_{model}_{suffix}.rom", PAGE_SIZE)
            basic_rom = read_image(args.source / f"BASIC_{model}_{suffix}.rom", PAGE_SIZE)
            bundle[start:start + 2 * PAGE_SIZE] = os_rom + basic_rom
        write_new(args.output, bundle)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


def multi(argv) -> None:
    parser = argparse.ArgumentParser(prog="build_bundle.py multi",
                                     description="Build the 448 KiB multi-language bundle from four 160 KiB bundles.")
    for language in LANGUAGES:
        parser.add_argument(language, type=Path, help=f"160 KiB {language.upper()} bundle")
    parser.add_argument("output", type=Path, help="new .rom file")
    args = parser.parse_args(argv)
    try:
        bundles = {language: read_image(getattr(args, language), BUNDLE_PAGES * PAGE_SIZE)
                   for language in LANGUAGES}
        english = bundles["en"]
        for language, bundle in bundles.items():
            for page in (2, 3, 6, 7):  # AMSDOS and Multiface 2 are stored once
                if bundle[page * PAGE_SIZE:(page + 1) * PAGE_SIZE] != english[page * PAGE_SIZE:(page + 1) * PAGE_SIZE]:
                    raise ValueError(f"{language} bundle page {page} differs from the English AMSDOS/MF2 page")
        output = bytearray(english)
        for language in ("fr", "es", "da"):
            for offset in MODEL_OFFSETS.values():
                output += bundles[language][offset * PAGE_SIZE:(offset + 2) * PAGE_SIZE]
        write_new(args.output, output)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")


def main() -> None:
    if len(sys.argv) > 1 and sys.argv[1] == "multi":
        multi(sys.argv[2:])
    else:
        single(sys.argv[1:])


if __name__ == "__main__":
    main()
