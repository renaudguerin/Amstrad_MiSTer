# Amstrad CPC, Plus and GX4000 for MiSTer

![Amstrad CPC, Plus and GX4000 core](docs/images/banner.jpg)

This experimental fork of the [MiSTer Amstrad core](https://github.com/MiSTer-devel/Amstrad_MiSTer) supports classic CPC models and adds an Amstrad Plus/GX4000 path. Classic CRTC types 0, 1, 2 and 4 are available. Their timing work draws on original hardware and the [Amstrad CPC CRTC Compendium](https://shaker.logonsystem.eu/).

The core is in active development. Many games run, but compatibility is incomplete. See [known issues](docs/known-issues.md) before reporting a problem and the [roadmap](docs/roadmap.md) for the broad direction.

## Install

1. Download the latest `.rbf` from [Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases).
2. Copy it to `/media/fat/_Computer/` on the MiSTer SD card.
3. For classic CPC models, copy [`boot.rom`](roms/boot.rom) to `/media/fat/Games/Amstrad/boot.rom`. Choose English, French, Spanish or Danish under **Hardware → Firmware language** and apply it with **Reset & apply changes**. An older 160 KiB bundle supplies English only. Plus and GX4000 boot from a cartridge.
4. Put disk images (`.DSK`), tapes (`.CDT`), cartridges (`.CPR` or `.CRO`) and CRO ROM sets (`.CRO`) in `/media/fat/Games/Amstrad/`. For a classic CPC, set **Hardware → Plus model** to **Off**, choose a **Model**, and select **Reset & apply changes**. To run a cartridge on a specific Plus model, select that model before using **Load cart/ROM set**.

For a disk, `CAT` lists files and `RUN"program` starts a BASIC program. `|A` and `|B` select drives. Tape loading supports up to 3.5 MiB of a `.CDT` file with `|TAPE` and `RUN"`. Tape seek and rewind are not supported. **Audio & Video → Tape sound** plays the tape signal, loading and saving, through the audio output; it is off by default.

See [ROM setup and expansion slots](roms/README.md) for firmware overrides, loading a `.rom` or `.eNN` file into a slot, and CRO ROM sets (`.cro`).

### Blank disks

The core cannot create or enlarge a disk image, so formatting on the CPC works
only within the space that the DSK file already has. Copy one of these to
`/media/fat/Games/Amstrad/` under a new name. Every track has room for the larger
formats, within the sides and tracks of each image:

- [`blank-3-inch.dsk`](disks/blank-3-inch.dsk): one side, 42 tracks. It is formatted
  as DATA (178K), so you can `SAVE` to it at once.
- [`blank-80-tracks.dsk`](disks/blank-80-tracks.dsk): two sides, 80 tracks,
  unformatted. It is for formats that need a ROM such as ParaDOS.

**Developer → New blank disk in A** creates a copy of the first one in the core's
games folder, as `blank_001.dsk` or the first free number, and puts it in drive A.
MiSTer Main has to write the file, and the released Main cannot do it yet. It shows
"MiSTer Main cannot create disks" and changes nothing. An unofficial
[test build of Main](https://github.com/renaudguerin/Main_MiSTer/releases/tag/amstrad-test-20261229)
adds it, for this core only.

### Plus cartridges

**Load cart/ROM set** is available on every model. A `.CPR` always
loads as a Plus cartridge. For a `.CRO`, the core decides at the end of the
download using the first group. A `GTGT` hint for one machine family selects
that family. A hint for both families follows the running machine. With no
known machine bits in the hint, a BANKABLE ROM selects the cartridge path.
A ROM without `RTYP` counts as BANKABLE. Otherwise the file is a classic ROM set.

A Plus machine runs only from a cartridge: resetting into a Plus model with
none loaded shows **Plus needs a cartridge** and leaves the previous screen
(not at core start, so a shortcut can load its cartridge first).
A cartridge starts on the **Plus model** chosen in the menu, even if you have
not applied it. If the menu says **Off**, a running Plus model is kept, and a
classic CPC switches to 6128+.
A classic ROM set applies to the selected classic model. On a Plus machine,
a classic set shows **ROM set needs classic CPC** and the previous cartridge
stays available. A cartridge load preserves any applied classic ROM set. MiSTer
does not remember files loaded from this menu entry.

A CRO cartridge can hold up to eight 512 KiB groups. It starts with the first
group, which must contain a BANKABLE ROM. Programs can switch groups using
the cartridge-read protocol proposed in §5.3 of the CRO emulator integration
guide. Files with further groups load with **Cartridge loaded (ROMs skipped)**.
A refused CRO cartridge shows **Cartridge refused** and keeps the previous
cartridge. See [CRO cartridge rules](roms/README.md#load-a-plus-cartridge-cro)
for placement and validation.

### GX4000 shortcut

Copy [GX4000.mgl](docs/GX4000.mgl) into `/media/fat/_Console/`. It uses the
Amstrad bitstream in `_Computer`, shares the Amstrad games directory, and
has its own saved settings. Open the shortcut, then use **Load cart/ROM set** to
select a `.CPR` or `.CRO`.

Each release also attaches `GX4000.mgl`. MiSTer resolves its
`<rbf>_Computer/Amstrad</rbf>` to the alphabetically last file in
`_Computer` whose name starts with `Amstrad_` or `Amstrad.`. A renamed
official core such as `Amstrad_official_….rbf` sorts after this fork's dated
builds and wins, so the shortcut opens a core without Plus support. Keep the
official core under a name that doesn't start with `Amstrad_` or
`Amstrad.`, or edit the launcher's `<rbf>` to name this fork's dated build
without `.rbf`.

Official MiSTer Main builds containing commit `e8e915a60cee` select GX4000 at
launch through the generic MGL option setter. [Upstream Main change](https://github.com/MiSTer-devel/Main_MiSTer/commit/e8e915a60cee)

For Main builds that predate the change, including `MiSTer_20261010`, open
the shortcut, select
**Hardware → Plus model → GX4000**, choose **Reset & apply changes**, and
save settings once from the MiSTer system menu. Launching Amstrad from
`_Computer` uses its usual configuration.

### Menu

The main menu has **Load cart/ROM set** and **Load snapshot** on every
machine. Classic models show both disk drives and the tape loader. The
6128+ shows the drives, the 464+ shows the tape loader, and the GX4000
hides both. Those media rows and the ROM page follow the running model.

- **Hardware**: Plus model, Model, Firmware language, CRTC, Gate Array,
  Distributor, FDC and CPU timings.
- **Expansions**: Playcity, Multiface 2 (enabled by default except on
  GX4000), mice, and the Dandanator loader (classic machines only).
- **Audio & Video**: picture, [Video sync](docs/README.md#sync-filter-and-crt-response),
  display, stereo and tape sound settings. Select **CTM-644 (exp.)** under
  **Video sync** to try the experimental monitor timing; **Full** remains the
  default.
- **Input**: Joysticks swap, SNAC and keyboard mapping.
- **ROMs** loads individual ROMs into classic slots or the shared
  [32-slot Plus board](roms/README.md#plus-upper-roms) on the 6128+ and
  464+. The GX4000 hides this page.
- **Developer**: SSM markers, snapshot saving and new blank disks.

Changes to Plus model, Model, Firmware language, CRTC, Gate Array and
Distributor take effect when the machine resets. **Reset & apply changes** appears on
the Hardware page when changes are pending. **Reset** on the main menu
also applies them. Saved settings apply at the next core launch.
Model, Firmware language, CRTC and Gate Array appear when the requested Plus
model is **Off**. Distributor is hidden when the requested model is **GX4000**.
These Hardware rows can change while the current machine keeps running.
**Reset & detach Dandanator** appears under Expansions while a Dandanator
ROM is loaded.

### Keyboard shortcuts

On a keyboard without a numeric keypad, use **F1–F9** for CPC **f1–f9**,
**F10** for **f0**, **Page Down** for **f.** and **End** for the small
**ENTER** key. Both PC Enter keys send CPC **RETURN**. The **Keypad**
setting leaves the dedicated navigation keys unchanged.

**Insert** sends CPC **COPY**. With **Keypad → Symbols**, keypad **0** and
**5** also send COPY. On compact keyboards you can set **Input → Right
Shift** to **Copy**. The other choices are **Backslash** (default) and
**Shift**. If you previously saved **Shift**, select it again and save
your settings. The new three-way option uses a different pair of bits.

With the OSD closed, **F11** requests a Multiface 2 interrupt on CPC
computers. On the 6128+ and 464+, install [`boot.rom`](roms/boot.rom)
for the Multiface ROM even if you boot from a cartridge. The Multiface
replaces the lower cartridge window while paged in. [Compatibility with original Plus hardware and Multiface software
is unverified](docs/evidence/plus.md#asic-romdis-mf2). The GX4000 has
no Multiface option and ignores **F11**. **Left Alt + F11** resets the
machine on every model.

### Classic CRTC selection

**Hardware → CRTC** offers Type 1 (the default), Type 0, experimental
Type 2 (Motorola MC6845) and experimental Type 4 (cost-reduced 40226 ASIC).
Type 2 covers progressive timing and parts of interlaced timing.
Type 4 models the 40226's integrated video and Gate Array. Both have limited
title coverage. Plus and GX4000 use their built-in Type 3.

All CRTC types support snapshot loading and saving. Type 4 uses classic
CPC snapshots. For the closest video timing, select and apply the same
classic CRTC before restoring a snapshot made by the core. See
[snapshot format and restore behaviour](docs/README.md#snapshots).

### Classic Gate Array selection

**Hardware → Gate Array** offers **40010** (the default) and **40007 (exp.)**,
based on tests on a CPC 464. They can differ in the first pixels after
a program changes the screen mode in the middle of a line, or cuts the horizontal
sync short. Software that does neither looks the same on both. The choice is
independent of Model and CRTC. Type 4 has its own Gate Array, so it greys this
row and ignores the choice. Snapshots do not record it.

The **40007 (exp.)** model follows photographs of a single machine whose operator
reports a 40007; the package marking has not been photographed, and the
measurements do not yet separate a 40007 from a 40008. See
[the measurements](docs/evidence/classic.md#ga-early-serializer).

### Screen color

**Audio & Video → Screen color** is one shared setting for classic CPC, Plus
and GX4000: **Color**, **Green (GT-65)**, **White (MM-12)**, **Amber** and
**Cyan**. Classic models always use the Gate Array colour levels (the old
**Color (ASIC)** option is removed); Plus and GX4000 always use the full
4096-colour ASIC output. **Green (GT-65)** and **White (MM-12)** name the
Amstrad monitors they model, keeping each machine family's existing 9:3:1
luminance curve (half level 0.50 on classic, 0.40 on Plus).

### Border

**Audio & Video → Border** chooses how much of the CPC raster a scaled
output shows. **Full** keeps the whole picture. **Narrow** keeps a 672×216
window, the standard 640×200 firmware picture with a small margin; 216 lines
fill a 1080p screen at exactly 5× vertically. **None** crops to the 640×200
firmware picture itself. On classic Types 0–2 the window stays aligned to
Modes 0 and 1. Mode 2 starts one dot earlier, so **None** cuts its first
dot and shows one border dot on the right. Overscan software loses its edges in both Narrow and
None, so use **Full** for titles that draw in the border or move the picture.
Both crops take precedence over Vertical crop. Direct Video keeps the full
raster. **CTM-644 (exp.)** and **Raw CRT** grey out and ignore **Border**,
**Pixel clock** and **Scandoubler Fx**; saved choices apply again in **Full**
or **Raw pixels**. **Vertical crop** still works in **CTM-644 (exp.)** when
the output supports it; **Raw CRT** bypasses it. An unscaled analog output
blanks the cropped area without enlarging the picture.

## Features

- CPC 464, 664 and 6128 modes, two disk drives, expansion ROMs, joystick and mouse support, Multiface 2, and basic CDT tape input.
- A USB or PS/2 mouse appears to software as a Kempston, Symbiface II and Multiplay mouse at once (**Expansions → Mouse (Kempston/SF2/MP)**, on by default; MP is Multiplay). **Expansions → AMX Mouse** instead turns mouse movement into joystick 1 signals, as the AMX mouse does through the joystick port, for AMX-era software such as AMX Art.
- Plus and GX4000 cartridge loading, ASIC palette and sprites, split screen and scrolling, raster interrupts, and three channel audio DMA.
- Selectable classic CRTC profiles and sync filtering.
- Classic CPC and CPC+ snapshot loading. **Developer → Save snapshot** captures a classic, Plus or GX4000 machine to DDR3. [Getting the file](docs/README.md#snapshots) needs a MiSTer Main with Amstrad snapshot support or the host tool.

Compatibility and hardware accuracy vary by title and feature. Please include the core release or commit, machine model, media, reproduction steps and a photograph or capture in [bug reports](https://github.com/renaudguerin/Amstrad_MiSTer/issues).

## Build and contribute

See [building](docs/building.md), [simulation tests](sim/README.md), [documentation](docs/README.md) and [credits](CREDITS.md). The FPGA project is `Amstrad.qpf` and targets Quartus Prime Lite 17.0.2.
