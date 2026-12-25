# Amstrad MiSTer System ROMs

This directory contains the firmware and system ROM files required to run the Amstrad CPC core on MiSTer FPGA.

The supplied `cpc464nd.eZ0` is byte-identical to the file in upstream
MiSTer's release directory, and the first 160 KiB of `boot.rom` are
byte-identical to upstream's `boot.rom`.
[Upstream boot bundle](https://github.com/MiSTer-devel/Amstrad_MiSTer/blob/6c2c39b6607f/releases/boot.rom) ·
[Upstream 464 override](https://github.com/MiSTer-devel/Amstrad_MiSTer/blob/6c2c39b6607f/releases/cpc464nd.eZ0)

## System firmware

### `boot.rom`
The multi-machine system ROM bundle provides the standard firmware for
classic CPC models. Plus and GX4000 get their firmware from a cartridge.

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
AmSpirit. The 6128 and 664 each have an AMSDOS page and a Multiface 2
page shared across languages.

### Firmware language

**Hardware → Firmware language** selects the English, French, Spanish or
Danish OS and BASIC for the classic CPC 6128, 664 and 464. The firmware
supplies the keyboard layout and character set, so keys follow that
country's CPC keyboard (AZERTY for French). Like the model, the choice
takes effect through **Reset & apply changes**. Plus models use their cartridge firmware and ignore it.

An older 160 KiB `boot.rom` still works: it contains English only, and
every language setting then runs the English firmware. A lower ROM or
BASIC slot that you load yourself takes precedence over the language
until you reload the firmware bundle or the core.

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
**Reset & apply changes**, then use **ROMs → Load into slot**. The load writes that model's bank
only and resets the running machine. It survives a core reset and is cleared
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

**Check old MGL launchers before running them.** Main looks up a visible
file menu entry. This core has no F0, F1, F2 or F3 entry, even though
the hardware still accepts those direct transfers. Main versions before
[the December fix](https://github.com/MiSTer-devel/Main_MiSTer/commit/cdae0f9edf03caa686a868f6a15ffb67e0b3611f)
can send a missing entry's file to drive A.

Use F8 for a cartridge or ROM set, F9 for a classic slot and F7 for a
Plus upper ROM. Select and apply the target machine first. Replace an
old 464 F7 entry with F9 and a `.eZ0` file for the 464 OS and BASIC.
Main sets the extension bits itself. Keep full firmware bundles in
`boot.rom`.

### Plus upper ROMs

On a running **6128+** or **464+**, use **ROMs → Load upper ROM**.
You still need a cartridge to boot the computer.

Load one headerless 16 KiB image per slot. For a `.rom` file, choose
**Upper ROM slot** (0–15) first. An extension from `.e00` to `.e1F`
selects the slot in hexadecimal and overrides the picker. For example,
`tools.e10` goes to slot 16. The stock v4 firmware scans up to slot 15.
Software can select slots 16–31 directly.

A fitted ROM takes priority over the cartridge at its own number, including
0 (normally BASIC) and 7 (disc firmware). Other numbers keep their cartridge
mapping. **Choose slot 7 carefully.** The stock system cartridge calls
slot 7 at `&C072` before scanning ROMs. An incompatible ROM such as classic
AMSDOS can prevent boot. **Clear Plus ROMs and reset** empties all 32 slots
and applies any pending Hardware settings.

Loading resets the machine. **Plus ROM refused** means the extension or
size was invalid. A 16,512-byte image may still have its 128-byte AMSDOS
header. A short or oversized replacement leaves that slot empty. An invalid
name or an empty file leaves existing ROMs alone.

The two Plus computers share the board. It survives resets, cartridge
loads, snapshot restores and model changes. Classic machines and the
GX4000 ignore it. Snapshots omit the ROM images, so fit the same ROMs
before restoring. Reloading the FPGA clears the board. Startup files
such as `boot.e0A` still load only the classic banks.

### Load a ROM set (.cro)

A [CRO file](https://github.com/Logon-System/CRO-Format) bundles several
ROMs with their slots. Select and apply a classic machine, then use
**Load cart/ROM set** from the main menu. The core routes the CRO at
the end of the download. The first group's four-byte little-endian `GTGT`
hint selects the classic or Plus path when its known bits name one family.
If it names both families, the running machine decides. If there is no usable
hint, a BANKABLE ROM in the first group selects the Plus path. A ROM without
`RTYP` counts as BANKABLE. Otherwise the classic path applies.

The classic path places ROMs from the first group:

- `LOW` replaces the lower OS ROM;
- `HIGH` with logical number 0–15 replaces that upper ROM;
- `MF2` replaces the Multiface 2 ROM.

Each ROM's data must be 16 KiB; a Multiface 2 ROM may also be 8 KiB.
Other ROMs in the first group (Plus `BANKABLE` ROMs, upper numbers above
15, a `HIGH` ROM without a logical number, other sizes, a second ROM for a
slot already filled) are skipped, and the core shows **ROM set loaded (ROMs
skipped)**. Later groups also trigger this notice. A ROM's type and
logical number must come before its data, as in every published CRO file.

The set applies to the selected model only and replaces the previous set;
the model's other slots keep their firmware, and the set's lower and
BASIC ROMs take precedence over **Firmware language**. A ROM loaded into a
slot afterwards replaces the set's ROM for that slot. The set becomes
visible only when the file's RIFF structure is intact up to its declared
end and its first group parsed completely; later groups are skipped
without checking their contents. A truncated or malformed file shows
**Cartridge refused** and the previous set stays applied. A direct transfer
through legacy ioctl index 2 can still lose the previous set on a broken
file. A CRO routed to the cartridge loader preserves the applied classic
set. If a Plus machine is
running, a CRO routed to the classic path shows **ROM set needs classic CPC**
and keeps the previous cartridge. Load the file again after each core start.

### Load a Plus cartridge (.cro)

Use **Load cart/ROM set** on the main menu. The first group's
`GTGT` hint or BANKABLE ROMs select the cartridge path under the rules
above. A successful cartridge load starts the Plus model chosen in the
menu without a separate reset. If the menu says **Off**, it keeps a
running Plus model or starts a 6128+ from a classic CPC.
The core loads up to eight
512 KiB groups and starts with the first group in the file,
which must contain a BANKABLE ROM. The cartridge program can switch groups
using the cartridge-read protocol proposed in §5.3 of the CRO emulator
integration guide. GNUM defaults to the group's zero-based position in the
file. GMSK masks the 19-bit cartridge address and defaults to `0x7FFFF`.
Machine reset keeps the selected group and clears the switching protocol's
state and status.

LOW, BANKABLE and HIGH ROMs use their physical number (RPHY) for pages 0–31
within each group. A ROM without RTYP counts as BANKABLE. HIGH ROMs above
page 31, Multiface 2 ROMs, and groups beyond the eighth are skipped with
**Cartridge loaded (ROMs skipped)**. Each ROM's RTYP and RPHY must precede
RDT so the core can stream the data. Missing pages and short page tails read
as zero.

Duplicate group numbers among the loaded groups, duplicate pages within a
group, payloads larger than 16 KiB, LOW or BANKABLE pages above 31, unknown
ROM types, ROMs without data, and malformed or incomplete files trigger
**Cartridge refused**. All groups of the previous cartridge stay available.
The core ignores bytes beyond the declared RIFF end. Load the file again
after each core start.

### Load ROM overrides at startup

Place overrides in `/media/fat/Games/Amstrad/` alongside `boot.rom`. For
example, Main loads `boot.e0A` into upper slot 10 on both disk models,
`boot0.e0A` into the 6128 bank, and `boot1.e0A` into the 664 bank. The same
prefixes work with `.eZZ` and `.eZ0`. Main has no startup name for the
CPC 464 bank. Use the ROM-set or selected-slot loader after startup.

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
