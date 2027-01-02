# Amstrad MiSTer ROM Setup and Expansion Slots

This directory contains the system firmware bundle (`boot.rom`) and tools for classic Amstrad CPC models.

The first 160 KiB of `boot.rom` and the included `cpc464nd.eZ0` are byte-identical to the official MiSTer Amstrad release files ([upstream `boot.rom`](https://github.com/MiSTer-devel/Amstrad_MiSTer/blob/6c2c39b6607f/releases/boot.rom) · [upstream `cpc464nd.eZ0`](https://github.com/MiSTer-devel/Amstrad_MiSTer/blob/6c2c39b6607f/releases/cpc464nd.eZ0)).

## System firmware (`boot.rom`)

Copy `boot.rom` to your MiSTer SD card at:

```text
/media/fat/Games/Amstrad/boot.rom
```

It provides built-in **English, French, Spanish and Danish** firmware for the classic CPC 6128, 664 and 464, along with AMSDOS and the Multiface 2 ROM (also used when you trigger Multiface 2 on the 464+ and 6128+).

- **Plus and GX4000:** These machines have no built-in firmware and always boot from a cartridge (`.CPR`, `.CRO` or `.XPR`). To use disks on a 6128+ or tapes on a 464+, you must supply and load a Plus System cartridge first.
- **Firmware language:** Choose English, French, Spanish or Danish under **Hardware → Firmware language** and apply with **Reset & apply changes**. The selected firmware also supplies that country's CPC keyboard layout (such as AZERTY for French) and character set. Older 160 KiB `boot.rom` files still work for English only.

### Rebuilding `boot.rom`

`boot.rom` is 448 KiB (twenty-eight 16 KiB pages: English 6128/664/464 OS, BASIC, AMSDOS and Multiface 2 in the first 160 KiB, followed by French, Spanish and Danish OS/BASIC pairs from the firmware set distributed with AmSpirit).

To build a single-language 160 KiB bundle from a folder of per-model ROMs (such as an AmSpirit ROM directory):

```sh
python3 roms/build_bundle.py /path/to/ROMs fr boot-fr.rom
```

To combine four single-language bundles (`en`, `fr`, `es`, `da`) into a multi-language `boot.rom`:

```sh
python3 roms/build_bundle.py multi boot-en.rom boot-fr.rom boot-es.rom boot-da.rom boot.rom
```

## Loading individual ROMs (classic CPC)

Select and apply the classic model you want under **Hardware → Model**, then use **ROMs → Load into slot**. The ROM loads into that model's bank, resets the machine, and stays loaded until you reload the FPGA core (it overrides **Firmware language** for Lower OS or Upper 0).

- **`.rom` file** (headerless 16 KiB): loads into whichever slot you picked under **ROMs → ROM slot** (**Lower OS** or **Upper 0–15**).
- **`.e00`–`.e1F` files** select upper slots 0–31 in hexadecimal. For example, `myrom.e0A` loads into slot 10. Each classic model keeps its own 32 slots. The core ignores `.e20`–`.eFF` and any pages beyond slot 31 in a multi-page file. Selecting a higher slot falls back to slot 0 (normally BASIC). Slot 7 is normally AMSDOS.
- **`.eZZ` file**: loads into the Lower OS ROM.
- **`.eZ0` file**: combined image containing Lower OS followed by upper slots starting at 0 (for example, `cpc464nd.eZ0` for the CPC 464).

### Persistent startup overrides

To load a ROM automatically every time the core starts, place it next to `boot.rom` in `/media/fat/Games/Amstrad/` using MiSTer's naming prefixes:

- `boot.eNN` — loads into upper slot `NN` on both disk models (6128 and 664).
- `boot0.eNN` — CPC 6128 only.
- `boot1.eNN` — CPC 664 only.

The same prefixes work with `.eZZ` and `.eZ0`. MiSTer Main does not have a startup prefix for the CPC 464; use **Load into slot** or a `.CRO` ROM set after startup.

## Plus upper ROMs

The 6128+ and 464+ share a **32-slot upper ROM board** (ignored by classic models and GX4000). You still need a cartridge to boot the machine.

1. Switch to **6128+** or **464+** and boot a cartridge.
2. Open **ROMs → Load upper ROM** and pick a headerless 16 KiB ROM (a 16,512-byte file still has its 128-byte AMSDOS header and will be refused).
   - For a `.rom` file, pick **Upper ROM slot** (0–15) first.
   - A `.e00`–`.e1F` extension selects slots 0–31 in hexadecimal and overrides the slot picker (stock v4 firmware scans slots 0–15; software can address 16–31 directly).

A loaded ROM takes priority over the cartridge at that slot number. **Be careful with slot 7:** the stock Plus System cartridge calls slot 7 during boot, so loading an incompatible ROM (such as classic AMSDOS) there can prevent the machine from booting. Use **Clear Plus ROMs and reset** to empty all 32 slots and recover.

The Plus ROM board persists across resets, cartridge swaps, snapshot loads and model changes until you clear it or reload the core. Snapshots do not store ROM contents, so load the same ROMs before restoring a snapshot.

## Extended cartridges

Choose **Cart/ROM set** for ordinary CPR, [extended CPR or XPR](https://github.com/EdouardBERGE/rasm#extended-cartridge-xpr-and-cpr-as-true-existing-hardware-usage). Each block holds 32 pages of 16 KiB. Extended CPR accepts `cb00` through `cb95` (three blocks). XPR accepts pages 0–511 (sixteen blocks) and requires `NBBK` set to 32. Both fit on a 32 MiB SDRAM module.

Reset selects block 0. Software selects a block by reading page 0 at offset `&3FFF` minus the block number. The read returns the old block's byte and the next read uses the new block. A selector beyond the last block leaves the mapping unchanged. Missing pages and unused bytes read as zero.

A refused `.XPR` leaves the previous cartridge loaded. A refused `.CPR` leaves the machine without a cartridge. The core refuses snapshot saves outside block 0 because SNA v3 cannot store the selected block.

## CRO cartridges and ROM sets

[CRO](https://github.com/Logon-System/CRO-Format) is a container format that bundles multiple ROMs with their slot assignments. Load a `.CRO` file from **Cart/ROM set** on the main menu.

### Load a ROM set (.cro)

On a classic CPC, a classic `.CRO` ROM set installs its Lower OS, Upper 0–15 (16 KiB each) and Multiface 2 (8 or 16 KiB) ROMs for the currently active model and resets the machine. It replaces any previously loaded ROM set, takes priority over **Firmware language**, and stays loaded until the core restarts. Loading a classic ROM set while a Plus machine is running shows **ROM set needs classic CPC** and leaves the current cartridge untouched.

### Load a Plus cartridge (.cro)

A `.CRO` cartridge immediately boots on the **Plus model** chosen in the Hardware menu (or keeps the running Plus model / defaults to 6128+ if **Plus model** is **Off**). Up to **sixteen 512 KiB groups (8 MiB)** are supported, with runtime group switching via the cartridge-read protocol from §5.3 of the CRO emulator integration guide.

### CRO routing and validation reference

Within each ROM, the payload (`RDT`) and its metadata (`RTYP`, `RLOG`, `RPHY`) can appear in any order. The loader buffers up to 16 KiB and decides where the ROM belongs when the ROM chunk ends.

- **Automatic routing:** The core inspects the first group at the end of the download. If its `GTGT` target hint names one machine family, that family is selected; if it names both, the running machine decides. Without a target hint, a `BANKABLE` ROM (or a ROM without `RTYP`) selects the Plus cartridge path; otherwise it loads as a classic ROM set.
- **Classic ROM sets:** Reads `LOW`, `HIGH` (logical slot 0–15) and `MF2` from the first group only. Extra ROMs, unsupported sizes, duplicate slots or additional groups are skipped with **ROM set loaded (ROMs skipped)**. Malformed or truncated files show **Cartridge refused** and preserve the previous set.
- **Plus cartridges:** Uses `RPHY` (pages 0–31) for `LOW`, `BANKABLE` and `HIGH` ROMs within each group (up to 16 groups, `GNUM` defaults to group index, `GMSK` defaults to `0x7FFFF`). The cartridge starts on group number zero if present, otherwise the first group. `HIGH` pages above 31 and `MF2` ROMs trigger **Cartridge loaded (ROMs skipped)**. Duplicate group numbers, duplicate pages, payloads over 16 KiB, unknown ROM types, missing data, or truncated RIFF structures trigger **Cartridge refused** and keep the previous cartridge intact.

A 32 MiB SDRAM module holds both the running cartridge and the incoming 8 MiB image. A larger module does not increase the limit. For an otherwise valid cartridge with more than 16 groups, the core shows **Refused (over 8MB/16 groups)** after transfer and keeps the previous cartridge. The limit counts groups, including sparse ones. RIFF headers and metadata do not count against the 8 MiB capacity.

The core packs groups in file order, as described in §§5.1–5.2 of the [CRO guide](https://github.com/Logon-System/CRO-Format/blob/e2207323001949a027d44cd3b4b1e97cfecdf539/doc/CRO_Integration_Guide_for_Emulators.md). Each group ends after its highest page with data. A read applies the group's mask before adding its base, so a short group's 512 KiB window can reach into the next group. Holes, unused bytes in a page and space past the image read as zero.

### Note for older MGL launchers

This core unified the old separate ROM menu items into **Cart/ROM set** (`F8`), classic **Load into slot** (`F9`), and Plus **Load upper ROM** (`F7`). If you have custom `.mgl` launchers referencing older file slots (`F0`–`F3`, or `F7` for a CPC 464), update them to use `F8` (cartridge/ROM set), `F9` (classic slot, including `.eZ0` for the 464), or `F7` (Plus upper ROM), and use a recent build of MiSTer Main.

---

## Core releases

Pre-compiled `.rbf` bitstreams are published on **[GitHub Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases/latest)** rather than stored in Git. Copy `Amstrad_YYYYMMDD.rbf` to `/media/fat/_Computer/`.
