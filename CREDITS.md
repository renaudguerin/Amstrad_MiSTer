# Credits

**Renaud Guérin** started this rewrite and expansion of the [MiSTer Amstrad CPC core](https://github.com/MiSTer-devel/Amstrad_MiSTer) in July 2026 to achieve hardware-accurate classic CPC timing and add full Amstrad Plus and GX4000 support in one core. Over 60% of the production RTL is new or rewritten (77.5% outside the Z80 CPU), covering the classic CRTC 0/1/2/4 engines, the Plus/GX4000 ASIC, the floppy disc controller, display/sync pipeline, ROM/CRO loaders, snapshot save/restore and the experimental CTM-644 CRT model, alongside targeted timing fixes to upstream's decap-derived 40010 Gate Array.

This file is the permanent home for attribution. Anyone redistributing this core, in source or as a compiled `.rbf`, should keep these credits intact alongside the per-file source headers.

## Original hardware research

Longshot's [Amstrad CPC CRTC Compendium](#amstrad-cpc-crtc-compendium) and SHAKER photographs provided the starting point for CRTC timing. Whenever documentation left a detail ambiguous or sources disagreed, custom diagnostic disks and cartridges were written and run on real CPC 464, 664, 6128, 6128 Plus, GX4000 and CTM-644 hardware.

By December 2026, this work produced over 360 diagnostic disk and cartridge builds and over 700 photographs from original machines, all preserved as automated Verilator regression tests. The [hardware evidence notes](docs/evidence/README.md) document each measured rule, the machine it ran on, and the simulation test that replays it.

## Amstrad CPC CRTC Compendium

Classic CRTC timing in this core draws on the **Amstrad CPC CRTC Compendium** by **Serge Querne (Longshot / Logon System)**, <https://shaker.logonsystem.eu>, licensed CC BY-NC-ND 4.0.

    // Technical information sourced from the "Amstrad CPC CRTC Compendium" by Longshot
    // (CC BY-NC-ND).

The Compendium's attribution directive asks for this notice in the source headers of CRTC emulation modules and in the visible credits of any product built from them. This core carries the line in `rtl/CRTC.v`, `rtl/crtc_type0_engine.v`, `rtl/crtc_type1_engine.v`, `rtl/crtc_type2.v`, `rtl/crtc_type34.v`, `rtl/pixels_40226.v`, `rtl/plus/pixels_40489.v`, `rtl/crt_filter.v`, `rtl/amstrad_display.v`, `rtl/full_video_transport.v`, `rtl/GA40010/video.sv`, `rtl/plus/asic_video.v`, `rtl/plus/asic_ga_timing.v` and `sim/sim_main.cpp`. Individual rules cite their Compendium section where implemented. New modules implementing Compendium behaviour must carry the notice too.

**If you redistribute or repackage this core, keep this section.** The Compendium represents decades of original hardware research, and preserving credit for its author is essential. The Compendium PDFs are not distributed with this repository; obtain them from the link above.

## Reference documentation and tools

- **Amstrad CPC CRTC Compendium**, Serge Querne (Longshot / Logon System) — primary written reference for CRTC behaviour.
- **SHAKER** test suite and real-hardware reference photographs, Logon System, <https://shaker.logonsystem.eu> — primary visual accuracy benchmark across CRTC types.
- **CPCWiki**, <https://www.cpcwiki.eu> — Gate Array, ASIC, disk format and hardware references.
- **Arnold V specification** (Issue 1.5, Amstrad, plus CPCWiki revisions) — Plus ASIC, cartridge mapping and bus documentation.
- **Kevin Thacker**, *Extra CPC Plus Hardware Information* and the 2002 CPC uPD765 FDC exerciser.
- **Grimware** and **Quasar**, for CPC and Plus hardware documentation.
- **AmSpirit** and **CPCSyntaxError**, for emulator cross-checks that helped identify edge cases to measure on original hardware.

## Upstream MiSTer core and contributors

This core builds on the June 2026 [MiSTer Amstrad CPC core](https://github.com/MiSTer-devel/Amstrad_MiSTer) (`6c2c39b6`) and the work of its authors and contributors:

- **Sorgelig** (Alexey Melnikov) — original author of the MiSTer and MiST Amstrad cores and creator of MiSTer.
- **Renaud Hélias** (CoreAmstrad / FPGAmstrad) — ancestor of parts of the video path (`rtl/crt_filter.v` descends from that lineage via Sorgelig's 2018 rework and JEMU).
- **Gyorgy Szombathelyi** — original Gate Array, floppy controller, tape player and Multiface 2 implementations.
- **skywalky** — 2020 FDC, keyboard, Multiface 2, fast CPU and CRTC cursor improvements, plus additional distributor names.
- **littlelazyexperiment** — 2023 MiST sync, CRTC, HSYNC filtering, video fetch order, disk/tape fixes and tape progress bar.
- **albconde** — Dandanator port and disk controller fixes.
- **Emashzed** — initial SNA snapshot loading, CPC 464 support and SNAC DB9 joystick support.

## Component provenance and rewrite breakdown

Over **60% of the production RTL is new or rewritten** compared to the June 2026 official core (**77.5%** excluding `rtl/T80/`), while `sys/` and third-party peripheral cores remain untouched. The table below shows each subsystem's status, approximate proportion of new or rewritten code, and original authors.

| Subsystem / Component | Status & proportion | Attribution & notes |
|---|---|---|
| **Plus / GX4000 ASIC & CRTC 3/4** (`rtl/plus/`, `rtl/crtc_type34.v`, `rtl/pixels_40226.v`) | **100% new** (~6,500 lines) | Written in this project (ASIC palette, 16 per-sprite memories, split/scroll, PRI, 3-channel audio DMA, CPR/CRO cartridges, Type 3/4 timing). `asic_ga_timing.v` adapts timing structure from Gyorgy Szombathelyi's `rtl/GA40010/`; `crtc_type34.v` keeps register/snapshot interface conventions from Sorgelig and Emashzed. |
| **Classic CRTC Types 0, 1, 2** (`rtl/CRTC.v`, `rtl/crtc_type0_engine.v`, `rtl/crtc_type1_engine.v`, `rtl/crtc_type2.v`, `rtl/classic_crtc_select.v`) | **~100% rewritten** (~2,000 lines) | Separate per-chip engines written in this project, replacing upstream's 347-line `UM6845R.v`. Retains register interface and snapshot hook conventions from Sorgelig and Emashzed. |
| **Video output, sync filter & CTM-644** (`rtl/amstrad_display.v`, `rtl/full_video_transport.v`, `rtl/crt_filter.v`, `rtl/crt_response*.sv`, `rtl/amstrad_video_*.sv`, `rtl/color_mix.sv`) | **~97% new/rewritten** (~3,000 lines) | Unified display pipeline, border crop, GT-65/MM-12 colour curves and experimental CTM-644 sync model written in this project. `crt_filter.v` descends from CoreAmstrad (Renaud Hélias) via Sorgelig's 2018 rework and JEMU. |
| **Snapshots** (`rtl/sna_*.v`, `rtl/plus/plus_sna_*.v`) | **100% new/rewritten** (~2,000 lines) | Standard SNA v3 load and save across all five CRTC types written in this project, building on Emashzed's initial snapshot header decoder (`sna_cpu_header.v`). |
| **ROM / CRO loaders & MMU** (`rtl/classic_rom_loader.v`, `rtl/rom_loader_route.v`, `rtl/cro_walker.v`, `rtl/cro_loader.v`, `rtl/rom_presence_map.v`, `rtl/Amstrad_MMU.v`) | **~99% new/rewritten** (~1,000 lines) | Multi-language firmware, slot routing, `.CRO` parser and 32-slot Plus ROM board written in this project, incorporating classic slot-loading code extracted from Sorgelig's `Amstrad.sv`. |
| **Motherboard, top-level, SDRAM, HID, i8255** (`Amstrad.sv`, `rtl/Amstrad_motherboard.v`, `rtl/sdram.v`, `rtl/tape_write_queue.v`, `rtl/hid.sv`, `rtl/i8255.v`) | **~70% new/rewritten** | Built on Sorgelig's core top and SDRAM controller (based on Till Harbaum's SDRAM module). Heavily reworked in this project for motherboard read-bus resolution, Plus/cartridge SDRAM arbitration, 464 tape relocation, Plus i8255 behaviour and menu reorganisation. |
| **Floppy disc controller** (`rtl/u765/u765.sv`) | **~42% rewritten** (+717/−514 lines) | Based on Gyorgy Szombathelyi's `u765` (with upstream fixes by skywalky, littlelazyexperiment and albconde). Sector sequencer, multi-track reads, `FORMAT TRACK` writes, `SCAN` commands, per-drive EDSK metadata and partial-block writes rewritten in this project (96/98 on Kevin Thacker's exerciser vs 30/97 upstream). |
| **Classic Gate Array** (`rtl/GA40010/`) | **~73% retained from upstream** (93.4% outside `video.sv`) | Original decap-derived module by Gyorgy Szombathelyi (from `40010-simplified_V03.pdf` by Gerald; later upstream work by skywalky, littlelazyexperiment and Emashzed; see also [AMSGateArray](https://github.com/codedchip/AMSGateArray)). Core 8-bit shifter deliberately preserved; targeted timing/latching fixes in `video.sv`, snapshot hooks and experimental 40007 option added in this project (see [docs/ga40010.md](docs/ga40010.md); 36AA trace uses Sean Riddle's die photos posted by Robcfg). |
| **Z80 CPU** (`rtl/T80/`) | **~99% retained from upstream** | Daniel Wallner's T80 core, with work by MikeJ, TobiFlex, Sean Riddle and Sorgelig. Minimal fixes in this project for `INT` sampling timing and snapshot state ports. |
| **PSG** (`rtl/YM2149.sv`) | **~92% retained from upstream** | MikeJ (2005), with later changes by Sorgelig. Register 7 reset state fixed in this project. |
| **Unchanged peripherals & template** (`rtl/playcity/`, `rtl/dandanator/cpc_dandanator.vhd`, `rtl/tzxplayer.vhd`, `rtl/*_mouse.v`, `rtl/joydb.sv`, `rtl/progressbar.v`, `sys/`) | **100% unchanged from upstream** | PlayCity by TotO / Slingshot / Sorgelig (<https://www.cpcwiki.eu/index.php/PlayCity>); Dandanator by Daniel Leon (Dandare), ported by albconde from [Manuel Teira's Calypso ports](https://github.com/teiram/calypso-ports); tape player by Gyorgy Szombathelyi (based on darfpga's c1530, updated by littlelazyexperiment); mice, SNAC DB9 and MiSTer `sys/` template unchanged. |

Individual source file headers remain authoritative where more specific than this table.

## Licensing notes

The core is distributed under the GNU General Public License. Keep all copyright and attribution notices intact in redistributed source.

Both [`rtl/T80/T80.vhd`](rtl/T80/T80.vhd) and [`rtl/YM2149.sv`](rtl/YM2149.sv) carry BSD-style clauses requiring their copyright notices, conditions and disclaimers to be reproduced **in synthesized/binary distributions** (`.rbf` releases) as well as in source.
