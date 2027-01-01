# Documentation

- [ROM setup and expansion slots](../roms/README.md)
- [Known issues](known-issues.md)
- [Roadmap](roadmap.md)
- [Hardware evidence](evidence/README.md)
- [40010 Gate Array timing investigation](ga40010.md)
- [Building the core](building.md)
- [Simulation tests](../sim/README.md)
- [Credits and attribution](../CREDITS.md)

The RTL and simulation suite are the source of truth for implementation details. CRTC timing rules cite Longshot's [Amstrad CPC CRTC Compendium](https://shaker.logonsystem.eu/), with direct observations on original hardware taking precedence. In RTL comments and tests, `HARDWARE VERIFIED` marks a behaviour measured on a real machine, and `MODEL LIMIT` marks an inferred rule. Each marker ID links to its entry in [hardware evidence](evidence/README.md).

## Sync filter and CRT response

Classic CPC demos frequently alter horizontal sync pulses mid-screen. On a real Amstrad monitor, the beam bends sideways and takes several scanlines to settle back into alignment. Sending those irregular sync pulses straight to a modern HDMI scaler usually causes the display to lose lock.

Choose how the core handles video sync under **Audio & Video → Video sync** (**Full** is the default):

| Mode | Output timing | What it is for |
|---|---|---|
| **Full** | Filtered, HDMI-safe | Default for normal play and demos. Keeps HDMI locked while shifting finished pixels to follow sync-width changes. |
| **CTM-644 (exp.)** | Filtered capture window with simulated monitor beam movement | Simulates how an Amstrad CTM-644 CRT bends, drifts and settles in response to unusual sync pulses while keeping HDMI locked. |
| **Raw CRT** | Unfiltered Gate Array sync and blanking | For a real 15 kHz CRT monitor or sync diagnostics. HDMI displays may lose lock. |
| **Raw pixels** | Same HDMI-safe capture window as Full, untouched pixels | Shows what the CPC emitted before Full's horizontal adjustments or CTM-644's beam movement, with raw vertical blanking. Useful for side-by-side comparison. |

### How CTM-644 (exp.) works

The experimental **CTM-644** mode runs two timing paths in parallel. The [sync filter](../rtl/crt_filter.v) generates steady horizontal timing so MiSTer's HDMI output stays locked, while the [monitor model](../rtl/crt_response.sv) tracks the Gate Array's original sync pulses and shifts each scanline inside the capture window where a CTM-644 beam would land. Nothing feeds back into CPC timing or interrupts.

In **CTM-644 (exp.)** and **Raw CRT**, **Border**, **Pixel clock** and **Scandoubler Fx** are disabled (your saved settings return when you switch back to **Full** or **Raw pixels**).

### Optional CTM-644 HDMI presets

The core models **where each scanline lands**, while the optional HDMI presets (`Amstrad_CTM644.zip` on [Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases)) model **how the phosphor dots and scanlines look**, calibrated from real photographs of our own CTM-644 monitor. Extract the zip to your SD card root (merging `Filters`, `Gamma`, `Shadow_Masks` and `Presets`).

- Start with **Amstrad CTM644 (no mask)** in MiSTer's video processing menu; it reproduces the beam shape at any resolution.
- Try **Amstrad CTM644** at fixed 1080p or 1440p to add the phosphor slot pattern. It darkens the image and automatically disables the mask below 1080 lines; switch back to the no-mask preset if you see moiré.
- Recommended settings: **Aspect ratio → Original**, **Screen color → Color**, **Pixel clock → 16MHz** and **Scandoubler Fx → None** (where selectable), with your display set to 1:1 pixels and sharpening/overscan off.
- Note that loading a MiSTer video preset saves MiSTer's video settings immediately (separately from the core's own settings). Because the shadow mask is applied after scaling, switch it off first when comparing **Raw pixels** against **CTM-644 (exp.)**.

**Measured accuracy and limits:** On SHAKER D3, the model matches the direction of horizontal lock or drift on **203 of 204** pages. Average peak-position error against photographs of a real CTM-644 is 4.6 Mode 2 dots on wide pulses (`R3=6`) and 6.2–7.2 dots on the narrowest pulses (`R3=3`). Horizontal displacement is capped at ±112 Mode 2 dots. On closely spaced double-sync stress patterns (PAIR 06), the model recovers too slowly and bends the top of the test ruler where the real monitor stays straight. [Vertical loss of lock](../rtl/crt_response_vertical.sv) is an approximation. See the [monitor measurements](evidence/classic.md#vid-ctm-track) for full details.

## RAM expansion

Choose **Expansions → RAM expansion**, then **Reset & apply changes** on the same page. The choice stays with the core when you change models. The GX4000 hides the option and always has 64 KB.

The menu shows the size of the card. It uses the same banks as the second 64 KB inside a 6128 or 6128 Plus. Those machines hide **64KB** because it would add no memory. If you selected **64KB** on a 464, the 6128 shows **None** and the 464 shows **64KB** again when you switch back, unless you changed the setting on the 6128.

| RAM expansion | 464, 664 or 464 Plus total | 6128 or 6128 Plus total |
| --- | ---: | ---: |
| None (default) | 64 KB | 128 KB |
| 1MB | 1088 KB | 1088 KB |
| 512KB | 576 KB | 576 KB |
| 64KB | 128 KB | Hidden |

The 6128 and 6128 Plus now default to **128 KB**. The official core and earlier builds of this one always had the expansion fitted, so select **512KB** or **1MB** if your software used it. BASIC still reports free space in its current memory map. Software has to switch banks to use the extra RAM.

## Snapshots

Use **Load snapshot** from the main menu to restore a `.SNA` file:

- On a classic CPC, loading a v3 snapshot created on a Plus or GX4000 automatically switches to that model. On a running Plus machine, the current model stays selected.
- Classic v2 and v3 files select the computer by machine type. Loading a smaller file leaves your selected card in place.
- A dump above 64 KB or a `MEM1` chunk gives a computer at least 128 KB of RAM until reset. A dump above 128 KB or any chunk from `MEM2` to `MEM8` gives it at least 576 KB. The GX4000 stays at 64 KB. The loader accepts raw and compressed memory chunks and ignores RAM beyond 576 KB.
- Snapshots do not include firmware, expansion ROMs or cartridge images, so load the same ROMs and cartridge first.
- For classic snapshots, select and apply the matching CRTC and Gate Array beforehand (the SNA format does not record the Gate Array).

**Developer → Save snapshot** closes the menu, writes a standard SNA v3 image to DDR3, and signals MiSTer Main to save it:

- The optional [test build of MiSTer Main](https://github.com/renaudguerin/Main_MiSTer/releases/tag/amstrad-test-20261229) saves 64 KB and 128 KB snapshots to `saves/Amstrad/snapshot_001.sna`, using the next free number. Saving larger snapshots directly to SD requires a newer test build than `amstrad-test-20261229`.
- For larger snapshots on that release, or any snapshot on stock Main, copy the image from DDR3 over SSH with [`sna_pull.py`](../scripts/hardware-loop/sna_pull.py) before taking another snapshot.

A snapshot saves 64 KB or 128 KB on a stock machine or one with a 64 KB card. With a 512 KB or 1 MB card it saves **576 KB**. The upper 512 KB of a 1 MB card is never saved. The core refuses to save while a page in that half is selected.

Saving 576 KB freezes the machine for about a quarter of a second. Avoid saving during disk or tape activity.

The standard 256-byte header gives the size of the RAM dump. All saved RAM follows in one continuous block. Plus and GX4000 snapshots end with a `CPC+` chunk. Older builds of this core restore only the first 128 KB of a 576 KB snapshot. See [known issues](known-issues.md) for format limits.

Implementation references: [Header decoder](../rtl/plus/plus_sna_header.v) · [Restore contract](../rtl/sna_apply.v) · [Profile selection](../rtl/Amstrad_motherboard.v)
