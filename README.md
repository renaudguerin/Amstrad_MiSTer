# Amstrad CPC, Plus and GX4000 for MiSTer

![Amstrad CPC, Plus and GX4000 core](docs/images/banner.jpg)

This experimental fork of the [MiSTer Amstrad core](https://github.com/MiSTer-devel/Amstrad_MiSTer) supports classic CPC models and adds an Amstrad Plus/GX4000 path. Classic CRTC types 0 and 1 are being refined against real hardware and the [Amstrad CPC CRTC Compendium](https://shaker.logonsystem.eu/).

The core is in active development. Many games run, but compatibility is incomplete. See [known issues](docs/known-issues.md) before reporting a problem and the [roadmap](docs/roadmap.md) for the broad direction.

## Install

1. Download the latest `.rbf` from [Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases).
2. Copy it to `/media/fat/_Computer/` on the MiSTer SD card.
3. Copy [`boot.rom`](roms/boot.rom) to `/media/fat/Games/Amstrad/boot.rom`. The core needs this file to boot. It holds English, French, Spanish and Danish firmware for the classic models, chosen under **Hardware → Firmware language** (applied by **Reset & apply changes**); an older 160 KiB `boot.rom` still works with English only.
4. Put disk images (`.DSK`), Plus cartridges (`.CPR`) or ROM sets (`.CRO`) in `/media/fat/Games/Amstrad/` and mount them from the core menu. For a classic CPC, open **Hardware**, set **Plus model** to **Off**, select **CPC 6128**, **CPC 664** or **CPC 464** under **Model**, and choose **Reset & apply changes**. For a `.CPR`, set the intended **Plus model** and reset before loading it; with **Plus model** at **Off**, a `.CPR` or Plus snapshot load selects a model itself (6128+ for a cartridge). A `.CRO` is **ROMs → Load ROM set**.

For a disk, `CAT` lists files and `RUN"program` starts a BASIC program. `|A` and `|B` select drives. Tape loading supports `.CDT` files with `|TAPE` and `RUN"`; tape seek and rewind are not supported. **Audio & Video → Tape sound** plays the tape signal, loading and saving, through the audio output; it is off by default.

See [ROM setup and expansion slots](roms/README.md) for firmware overrides, loading a `.rom` or `.eNN` file into a slot, and CRO ROM sets (`.cro`).

### Plus cartridges

**Load Plus cartridge** accepts `.CPR` only. With **Plus model** at **Off**,
loading one selects 6128+. A refused file shows **Cartridge refused**.

A `.CRO` loaded from **ROMs → Load ROM set** while a Plus model is already
running becomes the Plus cartridge and does not change the model. The core
uses the model that was running when the download started. The file's first
group must contain a BANKABLE ROM. A refused CRO leaves the previous
cartridge and shows **Cartridge refused**. A CRO whose first group had ROMs
the cartridge cannot hold shows **Cartridge loaded (ROMs skipped)**. See
[CRO cartridge rules](roms/README.md#load-a-plus-cartridge-cro) for placement
and file requirements.

MiSTer remembers the last `.CRO` and reloads it when the core starts, but
before the core knows which machine the saved options select. That reload
therefore always goes to the classic ROM set, so a CRO cartridge has to be
loaded again from **ROMs → Load ROM set** after each start in Plus mode.

### GX4000 shortcut

Copy [GX4000.mgl](docs/GX4000.mgl) into `/media/fat/_Console/`. It uses the
Amstrad bitstream in `_Computer`, shares the Amstrad games directory, and
has its own saved settings. Open the shortcut, then use **Load Plus cartridge**
to select a `.CPR`. A `.CRO` uses **ROMs → Load ROM set** once GX4000 is running.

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

The main menu holds the media loaders (drive, tape and snapshot entries
appear only when the selected machine has them) and these pages:

- **Hardware**: Plus model, Model, Firmware language, CRTC, Distributor,
  FDC and CPU timings.
- **Expansions**: Playcity, Multiface 2 (off by default), mice, and the
  Dandanator loader.
- **Audio & Video**: picture, display, stereo and tape sound settings.
- **Input**: joystick swap, SNAC and keyboard mapping.
- **ROMs**: ROM slot loading (classic only) and CRO ROM sets (classic and Plus).
- **Developer**: sync filter, SSM markers and snapshot saving, which are
  development aids.

Plus model, Model, Firmware language, CRTC and Distributor take effect
only at a reset. After
changing one, the Hardware page offers **Reset & apply changes** instead of
**Reset**; browsing the options never changes the running machine. Saved
settings apply at the next core launch. Model, Firmware language and CRTC
are classic-only and are hidden while Plus model is set to anything but Off. **Reset & detach Dandanator**
appears under Expansions while a Dandanator ROM is loaded.

### Classic CRTC selection

**Hardware → CRTC** offers Type 1 (the default), Type 0, experimental
Type 2 (Motorola MC6845) and experimental Type 4 (cost-reduced 40226 ASIC).
Type 2 covers progressive timing and parts of interlaced timing.
Type 4 models the 40226's integrated video and Gate Array. Both have limited
title coverage, and snapshot loading and saving are unavailable while either
is running. Plus and GX4000 use their built-in Type 3.

### Display

**Audio & Video → Display** shows one list per machine family. Classic
models offer **Color (GA)**, **Color (ASIC)**, **Green (GT-65)**, **Amber**,
**Cyan** and **White**. **Color (ASIC)** shows a classic machine with the Plus
ASIC's palette levels; it affects classic models only, because Plus models
always use the ASIC palette. Plus models offer **Color**, **Green**,
**Amber**, **Cyan** and **White (MM-12)**, saved separately from the classic
choice. **Green (GT-65)** and **White (MM-12)** name the Amstrad monitors they
model. Classic monochrome shades follow firmware ink order, as on a green
screen.

### Border

**Audio & Video → Border** chooses how much of the CPC raster a scaled
output shows. **Full** keeps the whole picture. **Narrow** keeps a 672×216
window, the standard 640×200 firmware picture with a small margin; 216 lines
fill a 1080p screen at exactly 5× vertically. **None** crops to the 640×200
firmware picture itself. Overscan software loses its edges in both Narrow and
None, so use **Full** for titles that draw in the border or move the picture.
Both crops take precedence over Vertical crop. Direct Video and Raw CRT keep
the full raster. An unscaled analog output blanks the cropped area without
enlarging the picture.

## Features

- CPC 464, 664 and 6128 modes, two disk drives, expansion ROMs, joystick and mouse support, Multiface 2, and basic CDT tape input.
- A USB or PS/2 mouse appears to software as a Kempston, Symbiface II and Multiplay mouse at once (**Expansions → Mouse (Kempston/SF2/MP)**, on by default; MP is Multiplay). **Expansions → AMX Mouse** instead turns mouse movement into joystick 1 signals, as the AMX mouse does through the joystick port, for AMX-era software such as AMX Art.
- Plus and GX4000 cartridge loading, ASIC palette and sprites, split screen and scrolling, raster interrupts, and three channel audio DMA.
- Selectable classic CRTC profiles and sync filtering.
- CPC+ snapshot loading. **Developer → Save snapshot** saves a classic CPC snapshot as a development aid, but saving it directly to the SD card is not yet available.

Compatibility and hardware accuracy vary by title and feature. Please include the core release or commit, machine model, media, reproduction steps and a photograph or capture in [bug reports](https://github.com/renaudguerin/Amstrad_MiSTer/issues).

## Build and contribute

See [building](docs/building.md), [simulation tests](sim/README.md), [documentation](docs/README.md) and [credits](CREDITS.md). The FPGA project is `Amstrad.qpf` and targets Quartus Prime Lite 17.0.2.
