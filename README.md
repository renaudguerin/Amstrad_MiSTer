# Amstrad CPC, Plus and GX4000 for MiSTer

![Amstrad CPC, Plus and GX4000 core](docs/images/banner.jpg)

A major rewrite and expansion of the [official June 2026 MiSTer Amstrad core](https://github.com/MiSTer-devel/Amstrad_MiSTer) that runs the entire Amstrad 8-bit family in one core: the classic CPC 464, 664 and 6128, the 464 Plus and 6128 Plus, and the GX4000 console.

Over **60% of the production RTL is new or rewritten** (over 75% outside the Z80 CPU core). Classic CRTC types 0 and 1, the floppy disc controller, the display pipeline, ROM handling and snapshot support have been largely or completely rewritten alongside a full Amstrad Plus/GX4000 ASIC implementation. For the classic 40010 Gate Array, because upstream's implementation is based on a decapped chip schematic, we deliberately retained the proven shift register and core circuit (~73% of upstream's Gate Array RTL) and changed only the timing where original-hardware tests and die photographs showed a mismatch (see [40010 Gate Array timing](docs/ga40010.md)). Experimental profiles for CRTC types 2 and 4, the early 40007 Gate Array and CTM-644 CRT monitor response are also included.

As of December 2026, **there are no known compatibility issues with real software**. All commercial GX4000 games, tested Plus homebrews and demos (including *Sonic GX*, *Eerie Forest*, *CRTC3*, *pHx* and *Fire & Forget II*), and demanding classic CPC demos (*DSC #4*, *Amazing Demo*, *Before the Flood* and others) run accurately. See [known issues](docs/known-issues.md) for current limits on experimental profiles and storage features, and the [roadmap](docs/roadmap.md) for what is planned next.

## Accuracy and methodology

This rewrite is the result of roughly five months and ~400 hours of work (over 1,500 commits since the June 2026 official core), built around real-hardware verification rather than guesswork or emulator comparisons:

- **Original hardware testing:** Timing and video work draws on **hundreds of custom test programs and over 700 photographs** captured on real CPC 464, 664, 6128, 6128 Plus, GX4000 and CTM-644 CRT hardware (over 360 diagnostic disk and cartridge builds).
- **Primary documentation:** Classic CRTC timing also draws on Serge Querne's (Longshot / Logon System) [Amstrad CPC CRTC Compendium](https://shaker.logonsystem.eu/). Across roughly 275 documented chip and board rules, the Compendium informs about half, while direct measurements on original hardware decided about a quarter (68 rules) and confirmed nearly half overall (134 rules), including 55 of 86 classic CRTC 0/1 rules.
- **[SHAKER 2.7 test suite](https://shaker.logonsystem.eu/):** On 830 shared Type 0 and Type 1 test targets, this core matches original CPC reference photographs on **812 (97.8%)** versus **511 (61.6%)** on the official June 2026 core. Across all five CRTC types (0–4), **1,923 of 2,010** directly measured targets match (**95.7%**), including **98.6%** on Plus/GX4000 Type 3.
- **Floppy disc controller (uPD765A):** Passes **96 of 98 tests** in Kevin Thacker's CPC FDC exerciser on a MiSTer, up from **30 of 97** (drive A) and **11 of 98** (drive B) on the official June 2026 core. Formatting (`FORMAT TRACK`) now writes real tracks to DSK images instead of silently doing nothing, and all three `SCAN` commands work.
- **Automated verification:** Every measured hardware rule is preserved in a suite of **133 Verilator simulation testbenches** (including full Z80 replays of our hardware probes), with each non-trivial RTL change independently reviewed and checked for Cyclone V timing closure. See the [hardware evidence notes](docs/evidence/README.md) for the measurements behind individual rules.

## Features

- **Full Amstrad family in one core:** Classic CPC 464, 664 and 6128; 464 Plus, 6128 Plus and GX4000.
- **Rewritten classic video & timing:** Separate cycle-accurate CRTC 0 (HD6845S) and CRTC 1 (UM6845R) engines, timing-corrected 40010 Gate Array (retaining upstream's decap-derived circuit; see [40010 notes](docs/ga40010.md)), plus experimental CRTC 2 (MC6845), CRTC 4 (40226) and early 40007 Gate Array profiles.
- **Complete Plus & GX4000 ASIC:** 4096-colour palette, 16 hardware sprites, split screen and smooth scrolling, programmable raster interrupts, 3-channel audio DMA, and `.CPR`/`.CRO`/`.XPR` cartridge support.
- **Rewritten uPD765A floppy controller:** Accurate sector reads/writes, multi-track reads, `FORMAT TRACK` writes, `SCAN` commands, and reliable dual-drive handling.
- **Flexible video output:** Clean **Full** sync filtering, **Border** cropping (**Full**, **Narrow**, **None**), shared **Screen color** modes (Color, GT-65 Green, MM-12 White, Amber, Cyan), **Raw CRT** for 15 kHz monitors, **Raw pixels** for comparison, and an experimental **CTM-644** CRT sync-response simulation paired with optional HDMI video filter presets based on real photographs of our own CTM-644 monitor.
- **Built-in firmware languages & ROM management:** English, French, Spanish and Danish classic firmware built into `boot.rom`, single-slot ROM loading (`.ROM`/`.eNN`), `.CRO` ROM sets, and a 32-slot upper ROM board for the 464 Plus and 6128 Plus.
- **Expansions & peripherals:** Up to 1 MB of banked RAM, PlayCity, Multiface 2, Dandanator, Kempston / Symbiface II / Multiplay mice (all active together by default), AMX Mouse via joystick 1, SNAC DB9 joysticks, and basic `.CDT` tape loading.
- **Standard SNA v3 snapshots:** Load and save standard SNA v3 snapshots on all five CRTC types, with no private extensions.

## Install

1. Download the latest `.rbf` from [Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases) and copy it to `/media/fat/_Computer/` on your MiSTer SD card.
2. Copy [`boot.rom`](roms/boot.rom) to `/media/fat/Games/Amstrad/boot.rom`. This supplies English, French, Spanish and Danish firmware for classic CPC models, plus the Multiface 2 ROM (also used on the 464+ and 6128+). An older 160 KiB `boot.rom` still works for English only.
3. Put disk images (`.DSK`, `.HFE`), tapes (`.CDT`), cartridges (`.CPR`, `.CRO`, `.XPR`) and classic ROM sets (`.CRO`) in `/media/fat/Games/Amstrad/`.
4. **Classic CPC:** Set **Hardware → Plus model** to **Off**, choose your **Model** and **Firmware language**, and select **Reset & apply changes**.
5. **Plus and GX4000:** These machines have no built-in ROM and always boot from a cartridge. To run a game cartridge, select your **Plus model** (optional; loading a cartridge from a classic CPC defaults to 6128+) and pick a `.CPR`, `.CRO` or `.XPR` under **Cart/ROM set**. To run disks on a 6128+ or tapes on a 464+, you must supply and load a **Plus System cartridge** (`.CPR`) first, then use the machine just like a regular CPC.
6. **Optional CTM-644 video presets:** Download `Amstrad_CTM644.zip` from [Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases) and extract it to your SD card root (merging `Filters`, `Gamma`, `Shadow_Masks` and `Presets`). Built from real photographs of our own Amstrad CTM-644 monitor, these HDMI presets recreate its phosphor slot pattern and beam shape, and can be used on their own or paired with **Audio & Video → Video sync → CTM-644 (exp.)**.

From BASIC on disk models, `CAT` lists files on the disk, `RUN"program` starts a BASIC or binary program, and some games boot with `|CPM`. Use `|A` and `|B` to switch drives. For tapes (`.CDT` up to 3.5 MiB), type `|TAPE` and `RUN"`. Tape seek and rewind are not supported. **Audio & Video → Tape sound** plays the cassette signal through the audio output (off by default).

See [ROM setup and expansion slots](roms/README.md) for firmware overrides, loading individual `.ROM`/`.eNN` files into classic or Plus slots, and `.CRO` details.

### GX4000 shortcut

Copy [GX4000.mgl](docs/GX4000.mgl) (also attached to each release) into `/media/fat/_Console/`. It launches the same Amstrad core from `_Computer`, shares `/media/fat/Games/Amstrad/`, and keeps its own saved settings. Open the shortcut and use **Cart/ROM set** to pick a `.CPR`, `.CRO` or `.XPR` cartridge.

Recent versions of MiSTer Main automatically select the GX4000 model when launching this shortcut. On older Main builds, open the shortcut once, set **Hardware → Plus model → GX4000**, select **Reset & apply changes**, and save settings from the MiSTer menu.

If you keep another Amstrad core in `_Computer/`, note that MiSTer resolves `<rbf>_Computer/Amstrad</rbf>` to the alphabetically last file starting with `Amstrad_` or `Amstrad.`. A renamed backup like `Amstrad_official.rbf` will sort after dated builds (`Amstrad_20261230.rbf`) and be launched instead. Either rename backups so they do not start with `Amstrad_` or `Amstrad.`, or point the `.mgl` file directly at the build you want.

### HFE disks and IPF conversion

Choose **Mount A** or **Mount B** to read an `.HFE` image. Both drives accept CPC double-density IBM MFM tracks (250 kbit/s, one or two sides). The core reads HFE v1 and v3 track data directly. It reports **write protected** even if the image allows writing. Use a writable DSK for saves or formatting.

For an IPF image, install Greaseweazle and a compatible CAPSImage library on your computer. Convert to **HFE v3** before mounting. The core does not open `.IPF` files directly.

```sh
gw convert disk.ipf 'disk.hfe::version=3:bitrate=250:interface=cpc_dd:encoding=isoibm_mfm'
```

When creating any HFE with Greaseweazle, specify `encoding=isoibm_mfm`. Images marked with an unknown encoding are rejected.

Keep the original IPF. HFE v3 can carry weak regions, changes of bit rate and partial bytes. Conversion can round timings or omit trailing unformatted cylinders. We tested this route with generated IPFs. Compatibility with preserved CPC titles remains unverified.

### Blank disks

MiSTer cannot enlarge an existing `.DSK` file, so formatting from the CPC only works within the tracks and capacity the image already has. Two ready-to-use blank disks are included in `disks/`. Copy either to `/media/fat/Games/Amstrad/` under a new name:

- [`blank-3-inch.dsk`](disks/blank-3-inch.dsk): single-sided, 42 tracks, pre-formatted as DATA (178K) so you can `SAVE` right away, with space for larger formats.
- [`blank-80-tracks.dsk`](disks/blank-80-tracks.dsk): double-sided, 80 tracks, unformatted, for extended formats such as ParaDOS.

**Audio & Video → Drive indicator** is off by default. **LED** shows a red light near the bottom right while the disc motor runs. **LED + Track** adds the current track of each mounted disc, for example `A:03 B:21`. Both drives share the motor signal, so both numbers can appear while only one head moves. The physical MiSTer disk LED keeps its usual storage activity.

**Developer → New blank disk in A** creates a copy of the 3-inch blank disk (`blank_001.dsk`, etc.) directly in your games folder and mounts it in drive A. Because MiSTer Main has to create the file on the SD card, this requires an optional [test build of MiSTer Main](https://github.com/renaudguerin/Main_MiSTer/releases/tag/amstrad-test-20270101) (used for the Amstrad core only); on stock Main the option shows a notice and changes nothing.

### Cartridges and `.CRO` files

**Cart/ROM set** works on every machine:

- `.CPR` and `.XPR` files load as Plus/GX4000 cartridges. [Extended cartridges](roms/README.md#extended-cartridges) support up to 1.5 MiB for CPR and 8 MiB for XPR with 32 pages per block.
- A `.CRO` file automatically loads as either a Plus cartridge or a classic CPC ROM set based on its header and contents (see [ROM setup and CRO rules](roms/README.md#load-a-rom-set-cro) for the exact routing rules).
- Loading a cartridge immediately boots it on the **Plus model** selected in the Hardware menu (even before you hit Reset). If **Plus model** is **Off**, a running Plus machine keeps its current model, and a classic CPC switches to **6128+**.
- Resetting into a Plus model with no cartridge loaded shows **Plus needs a cartridge** and leaves the current machine running.
- Multi-group `.CRO` cartridges support up to sixteen 512 KiB groups (8 MiB total on a 32 MiB SDRAM module) with runtime group switching. Files with extra unsupported ROMs or groups load with **Cartridge loaded (ROMs skipped)**; invalid files show **Cartridge refused** and keep the previous cartridge intact.

## Using the core

### Menu overview

The main menu shows **Cart/ROM set** and **Load snapshot** on every model. Disk drives and tape loading appear only on machines that have them (drives on classic CPC and 6128+, tape on classic CPC and 464+, neither on GX4000).

- **Hardware:** Plus model, Model, Firmware language, CRTC, Gate Array, Distributor, FDC speed and CPU timings. Changes to the hardware configuration take effect when you choose **Reset & apply changes** (or **Reset** on the main menu).
- **Expansions:** [RAM expansion](docs/README.md#ram-expansion), PlayCity, Multiface 2 (enabled by default on CPC and Plus computers, hidden on GX4000), Mice (Kempston/Symbiface II/Multiplay and AMX Mouse), and Dandanator (classic models only).
- **Audio & Video:** Aspect ratio, scaling, [Video sync](docs/README.md#sync-filter-and-crt-response), Border, Vertical crop, Scandoubler Fx, Pixel clock, Screen color, Drive indicator, Tape progressbar, Stereo mix and Tape sound.
- **Input:** Joysticks swap, SNAC and Keypad mode.
- **ROMs:** Load individual ROMs into classic slots or the 32-slot Plus expansion board (hidden on GX4000).
- **Developer:** SSM markers (for automated testing), Save snapshot and New blank disk in A.

### Keyboard shortcuts

See the [keyboard mapping guide](docs/README.md#amstrad-keyboard-mapping) for compact and Apple keyboards, punctuation by position, both keypad modes and BASIC key numbers. Saved Right Shift settings are ignored.

- **ENTER and RETURN:** Main Enter sends CPC **RETURN**. **AltGr** (Right Alt or Right Option), **keypad Enter** and **End** send CPC **ENTER**. Press **Ctrl + AltGr** for the firmware's `RUN"` shortcut.
- **Function keys:** F1–F9 send **f1–f9** and F10 sends **f0**. **Page Down** sends **f.** On compact keyboards, try **Fn + ↓** for Page Down and **Fn + →** for End. In **Keypad → Numbers**, keypad decimal sends **f.** In **Symbols** it sends **CLR**.
- **Backslash and French BASIC:** Use the key left of **1** or the extra ISO key next to **Left Shift**. Both send the CPC key beside Right Shift. English firmware types `\`, French types `$` (Shift gives `@`). Both Shift keys work as Shift.
- **COPY:** Press **Left Windows** (Left Command) or **Insert**. Keypad **0** and **5** also send **COPY** in **Symbols** mode.
- **Multiface 2 & Reset:** With the OSD closed, **F11** triggers the Multiface 2 on classic CPCs and on the 464+/6128+ (requires `boot.rom` on Plus; disabled on GX4000). **Left Alt + F11** resets any model.

### Classic CRTC and Gate Array profiles

- **Hardware → CRTC** offers **Type 1** (default, UM6845R), **Type 0** (HD6845S), and experimental **Type 2** (Motorola MC6845) and **Type 4** (cost-reduced 40226 ASIC). Types 0 and 1 are backed by extensive original-hardware testing; Types 2 and 4 have not yet been measured on physical machines and have limited title coverage. Plus and GX4000 always use their built-in Type 3.
- **Hardware → Gate Array** offers **40010** (default) and **40007 (exp.)**. The experimental 40007 model is based on our own tests and photographs of an early CPC 464 unit. They only differ in the first few pixels after a mid-line mode change or a shortened horizontal sync pulse; most software looks identical on both. Type 4 uses its own integrated Gate Array and ignores this setting.

### Video sync and recreating the CTM-644

Classic CPC demos often manipulate horizontal sync mid-screen, bending the picture on a real CRT while causing modern HDMI scalers to lose lock. Choose how the core handles sync under **Audio & Video → Video sync**:

- **Full (default):** HDMI-safe filtered sync that keeps a steady picture through sync tricks while shifting lines to match sync-width changes.
- **CTM-644 (exp.):** Simulates how an Amstrad CTM-644 monitor bends, drifts and settles in response to raw sync pulses while keeping HDMI locked (CPC timing and interrupts are untouched).
- **Raw CRT:** Unfiltered Gate Array sync and blanking for a real 15 kHz CRT monitor (HDMI may lose lock).
- **Raw pixels:** Untouched CPC pixels inside Full's HDMI-safe capture window, with raw vertical blanking, for side-by-side comparison.

The core models **where each scanline lands**; the optional HDMI presets in `Amstrad_CTM644.zip` (built from real photographs of our own CTM-644) model **how the phosphor dots and scanlines look**. Use either independently or combine both. Try **Amstrad CTM644 (no mask)** first at any resolution, or **Amstrad CTM644** at 1080p/1440p for the phosphor slot mask. See [Video sync, CTM-644 measurements and preset setup](docs/README.md#sync-filter-and-crt-response) for full details and limits.

### Screen color and Border

- **Audio & Video → Screen color** is shared across all models: **Color**, **Green (GT-65)**, **White (MM-12)**, **Amber** and **Cyan**. Classic CPCs use the Gate Array's 27-colour levels; Plus and GX4000 use the full 4096-colour ASIC output. Green and White model the Amstrad GT-65 and MM-12 monochrome monitors.
- **Audio & Video → Border** controls how much of the raster is shown on scaled output:
  - **Full** shows the entire overscan area (recommended for demos and games that draw in the border).
  - **Narrow** crops to 672×216 (the standard 640×200 screen with a small margin that scales at an exact 5× vertically on 1080p displays).
  - **None** crops tightly to the standard 640×200 firmware area.
  - Direct Video always outputs the full raster. In **CTM-644 (exp.)** and **Raw CRT** sync modes, **Border**, **Pixel clock** and **Scandoubler Fx** are disabled (your saved choices return when you switch back to **Full** or **Raw pixels**).

### RAM expansion

The CPC 6128 and 6128 Plus now start with **128 KB** by default. The official core and earlier builds of this one always fitted the 6128 with a RAM expansion: the official README describes 512 KB, and both decoded 1 MB. If your software needs more than 128 KB, choose **512KB** or **1MB** under **Expansions → RAM expansion**, then **Reset & apply changes**. The setting stays selected when you switch computers. The GX4000 always has 64 KB.

### Snapshots

All five CRTC types support loading and saving standard **SNA v3** snapshots with no private fields (classic models including CRTC 4 use the classic SNA format; Plus and GX4000 snapshots include the standard `CPC+` chunk). Select and apply the matching classic CRTC type before restoring a classic snapshot for the closest video timing.

The core saves **64, 128 or 576 KB** of RAM in one continuous block. It also loads snapshots that split RAM into memory chunks. Older builds of this core restore only the first 128 KB of a 576 KB snapshot. On a 1 MB card, the upper 512 KB is never saved. The core refuses to save while a page in that half is selected. Extended CPR and XPR cartridges must be in block 0 when saving because SNA v3 cannot record the block number.

Saving 576 KB freezes the machine for about a quarter of a second. Avoid saving during disk or tape activity.

**Developer → Save snapshot** captures the machine into DDR3. The optional [test build of MiSTer Main](https://github.com/renaudguerin/Main_MiSTer/releases/tag/amstrad-test-20270101) then saves the file directly to `saves/Amstrad/`. The earlier `amstrad-test-20261229` build refuses snapshots above 128 KB, so replace it if you use a 512 KB or 1 MB card. On stock Main, copy the snapshot over SSH with [`sna_pull.py`](scripts/hardware-loop/sna_pull.py). See [Snapshot details](docs/README.md#snapshots).

## Bug reports, building and credits

If you find a problem in any game, demo or utility, please open an [issue](https://github.com/renaudguerin/Amstrad_MiSTer/issues) with the release or commit, machine model, media, steps to reproduce, and a screenshot or photo if helpful.

- [Documentation (Video sync, CTM-644 simulation and Snapshots)](docs/README.md)
- [ROM setup and expansion slots](roms/README.md)
- [Known issues](docs/known-issues.md) and [Roadmap](docs/roadmap.md)
- [Hardware evidence](docs/evidence/README.md) and [40010 Gate Array notes](docs/ga40010.md)
- [Building the core](docs/building.md) and [Simulation tests](sim/README.md) (`Amstrad.qpf`, Quartus Prime Lite 17.0.2)
- [Credits and attribution](CREDITS.md)
