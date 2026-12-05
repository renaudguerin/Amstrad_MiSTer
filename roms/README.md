# Amstrad MiSTer System ROMs

This directory contains the firmware and system ROM files required to run the Amstrad CPC core on MiSTer FPGA.

The supplied `cpc464nd.eZ0` is byte-identical to the file in upstream
MiSTer's release directory, and the first 160 KiB of `boot.rom` are
byte-identical to upstream's `boot.rom`.
[Upstream boot bundle](https://github.com/MiSTer-devel/Amstrad_MiSTer/blob/6c2c39b6607f/releases/boot.rom) ·
[Upstream 464 override](https://github.com/MiSTer-devel/Amstrad_MiSTer/blob/6c2c39b6607f/releases/cpc464nd.eZ0)

## Required Files

### 1. `boot.rom` (Required)
The multi-machine system ROM bundle. The core **will not boot without this file**.

- **Structure**: 448 KiB containing twenty-eight 16 KiB chunks:
  - OS6128 + BASIC 1.1 + AMSDOS + Multiface 2 (English)
  - OS664 + BASIC 664 + AMSDOS + Multiface 2 (English)
  - OS464 + BASIC 464 (English)
  - French, then Spanish, then Danish: OS and BASIC for the 6128, 664
    and 464 (six chunks per language)
- **Installation**: Copy this file to your MiSTer SD card at:
  ```
  /media/fat/Games/Amstrad/boot.rom
  ```

The OS and BASIC pages come from the firmware set distributed with
AmSpirit. AMSDOS and Multiface 2 are stored once and shared by every
language.

### Firmware language

**Hardware → Firmware language** selects the English, French, Spanish or
Danish OS and BASIC for the classic CPC 6128, 664 and 464. The firmware
supplies the keyboard layout and character set, so keys follow that
country's CPC keyboard (AZERTY for French). Like the model, the choice
takes effect through **Reset & apply changes**. Plus models use their cartridge firmware and ignore it.

An older 160 KiB `boot.rom` still works: it contains English only, and
every language setting then runs the English firmware. A lower ROM or
BASIC slot that you load yourself takes precedence over the language
until the next core load.

To rebuild `boot.rom` from four single-language 160 KiB bundles:

```sh
python3 roms/build_bundle.py multi boot-en.rom boot-fr.rom boot-es.rom boot-da.rom boot.rom
```

To build a single-language 160 KiB bundle from a directory of per-model
ROMs, such as the ROM directory from your AmSpirit installation:

```sh
python3 roms/build_bundle.py /path/to/ROMs fr boot-fr.rom
```

The supported codes are `en`, `fr`, `es` and `da`. The tool replaces the
three OS/BASIC pairs and retains AMSDOS and Multiface 2 from the base
bundle. Copy a single-language bundle to `boot.rom` to make it the
English (default) firmware.

### Load a ROM into a slot

Select the classic machine under **Hardware → Model** and apply it with
**Reset & apply changes**, then use **ROMs → Load into selected slot**. The load writes that model's bank
only and resets into the model. It survives a core reset and is cleared
when you reload the FPGA core; use the startup filenames below for
persistent overrides.

- A headerless 16 KiB `.rom` file goes to the slot chosen under
  **ROMs → ROM slot**: **Lower OS** or **Upper 0** through **Upper 15**.
- A `.eNN` file names its upper slot in the extension, where `NN` is the
  two-digit slot number in hexadecimal: rename a ROM for slot 10 to
  `myrom.e0A`. The extension also reaches slots above 15. Slot 0 is
  normally BASIC, and slot 7 is normally AMSDOS on the disk models.
- `.eZZ` selects the lower OS ROM. `.eZ0` is a combined image: the lower
  ROM followed by upper slots starting at 0. The included
  `cpc464nd.eZ0` uses that format; select and apply CPC 464, then load it to
  install its bank. Its OS and BASIC are identical to the 464 pair in `boot.rom`,
  and its upper slots 1–7 contain filler.

A lower ROM or upper 0 loaded this way takes precedence over the
**Firmware language** pages for that model.

Earlier builds had separate **Load Main ROM**, **Load expansion** and
**Load CPC464 ROM** entries. They are gone: the selected-slot loader covers
all three, and a different firmware bundle is installed by copying it to
`boot.rom`. MiSTer no longer reloads a bundle remembered by the old
**Load Main ROM** entry, nor an expansion ROM remembered by the old
**Load expansion** entry; use a startup filename or a ROM set instead.

The core still accepts the old ioctl indexes 0, 1 and 3, so MGL launchers
that use them keep working; index 7 (Load CPC464 ROM) is retired. Index 2 now carries a ROM set, so an
old MGL that sent a `.eXX` file on index 2 no longer works. With a Plus
model already running, index 2 loads that `.CRO` as the cartridge. Main's own
startup loads use indexes 0 and 0x40/0x80/0xC0 and are unaffected.

### Load a ROM set (.cro)

A [CRO file](https://github.com/Logon-System/CRO-Format) bundles several
ROMs with their slots. **ROMs → Load ROM set** is available on a classic
CPC and on a Plus model. The core uses the model that is running when the
download starts.

On a classic CPC the core reads the file's first group:

- `LOW` replaces the lower OS ROM;
- `HIGH` with logical number 0–15 replaces that upper ROM;
- `MF2` replaces the Multiface 2 ROM.

Each ROM's data must be 16 KiB; a Multiface 2 ROM may also be 8 KiB.
Other ROMs in the first group (Plus `BANKABLE` ROMs, upper numbers above
15, a `HIGH` ROM without a logical number, other sizes, a second ROM for a
slot already filled) are skipped, and the core shows **ROM set loaded (ROMs
skipped)**. Later groups are skipped without a notice. A ROM's type and
logical number must come before its data, as in every published CRO file.

The set applies to the selected model only and replaces the previous set;
the model's other slots keep their firmware, and the set's lower and
BASIC ROMs take precedence over **Firmware language**. A ROM loaded into a
slot afterwards replaces the set's ROM for that slot. The set becomes
visible only when the file's RIFF structure is intact up to its declared
end and its first group parsed completely; later groups are skipped
without checking their contents. A truncated or malformed file leaves the
model on its boot firmware, without the previous set. MiSTer
remembers the file and reloads it when the core starts, for the classic
model saved in the core's options.

With a Plus model already running, the same menu item loads the CRO as the
Plus cartridge and does not change the model. Placement follows the
cartridge rules below. A refused file leaves the previous cartridge.
MiSTer's reload at core start runs before the core knows which machine the
saved options select, so it always goes to the classic ROM set: load a CRO
cartridge again after each start in Plus mode.

### Load a Plus cartridge (.cro)

With a Plus model already running, **ROMs → Load ROM set** loads a CRO as
the Plus cartridge and does not change the model. **Load Plus cartridge**
is `.CPR` only; with Plus model at Off it selects 6128+. Only the first group supplies
pages, and it must contain a BANKABLE ROM. LOW, BANKABLE and HIGH ROMs use their
physical number (RPHY) for pages 0–31. A ROM without RTYP counts as BANKABLE.
HIGH ROMs above page 31 and Multiface 2 ROMs are skipped, and the core shows
**Cartridge loaded (ROMs skipped)**. Each ROM's RTYP and RPHY must precede RDT so
the core can stream the data. Short pages are zero-filled. Duplicate pages,
payloads larger than 16 KiB, LOW or BANKABLE pages above 31, unknown ROM types,
ROMs without data, and malformed or incomplete files are refused: the core shows
**Cartridge refused** and the previous cartridge stays loaded. Bytes after the
end of the file's RIFF data are ignored.

### Load ROM overrides at startup

Place overrides in `/media/fat/Games/Amstrad/` alongside `boot.rom`. For
example, Main loads `boot.e0A` into upper slot 10 on both disk models,
`boot0.e0A` into the 6128 bank, and `boot1.e0A` into the 664 bank. The same
prefixes work with `.eZZ` and `.eZ0`. Main has no startup name for the
CPC 464 bank; use a remembered ROM set instead, or the selected-slot
loader.

The **Distributor** setting changes the PPI jumpers read by the firmware.
The installed OS/BASIC pair supplies the CPC's keyboard layout. **Right
Shift** and **Keypad** are separate host key mapping options.

---

## Looking for Core Bitstream Releases (`.rbf`)?

Pre-compiled core bitstreams are **not** stored in this git repository to avoid repository bloat.

Official releases and release bitstreams are published on GitHub Releases:
👉 **[Latest Release on GitHub](https://github.com/renaudguerin/Amstrad_MiSTer/releases/latest)**

### Core Installation
Download `Amstrad_YYYYMMDD.rbf` from the release assets and copy it to:
```
/media/fat/_Computer/Amstrad_YYYYMMDD.rbf
```
