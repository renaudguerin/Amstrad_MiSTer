# Known issues

The [latest release](https://github.com/renaudguerin/Amstrad_MiSTer/releases) is the recommended build for everyday use.

There are **no known compatibility issues with real commercial games, homebrews or demos** on classic CPC (CRTC 0 and 1), Amstrad Plus or GX4000.

> **Note on *No Exit* and *Pro Tennis Tour* (GX4000):** Corrupted early `.CPR` dumps of these two games circulate online with overwritten startup bytes. Some emulators patch around them, but clean dumps (such as those from C4CPC archives) boot and run without issue.

## Current limits

- **Experimental hardware profiles:** Classic **CRTC Type 2** (MC6845) and **CRTC Type 4** (40226) are built from documentation and SHAKER reference photographs rather than measurements on physical machines, and have limited title coverage. **Gate Array 40007 (exp.)** is based on tests on one early CPC 464 and has a couple of minor edge-case differences under `OUTI` sync cuts.
- **Experimental CTM-644 CRT simulation:** Reproduces the direction of horizontal lock or drift on 203 of 204 SHAKER D3 tests, but beam deflection amplitude is approximate and closely spaced double-sync patterns (such as PAIR 06) recover too slowly. Vertical loss of lock is an approximation.
- **Synthetic test-suite edge cases:** A small number of SHAKER 2.7 edge cases still differ from reference photographs, mostly CRT beam-geometry tests and two Type 1 interrupt-timing phase tables (`CP (HL)` and `ADD HL,DE`, where real CPC 6128 units also vary slightly from one another).
- **Snapshot saving:** **Developer → Save snapshot** writes a standard SNA v3 image to DDR3. Saving directly to the SD card requires an optional [test build of MiSTer Main](https://github.com/renaudguerin/Main_MiSTer/releases/tag/amstrad-test-20261229); on stock Main, copy the snapshot out over SSH with the [host script](../scripts/hardware-loop/sna_pull.py).
- **Expanded RAM and snapshots.** Contents above 128 KB are not saved. Saving is refused while a bank above the first 128 KB is selected. Even a successful save can lose data if a program uses those banks.
- **Snapshot format limits:** Snapshots use only standard SNA v3 fields and do not include ROM or cartridge images, so load the same firmware, expansion ROMs and cartridge before restoring. The first frame after restore can differ while video state rebuilds. Interlace field parity and the CRTC 3 sixteen-frame status phase are not stored in SNA v3 and restart at their power-on phase. For raster-sensitive software, save and restore with **Hardware → CPU timings** set to **Original** (in **Fast**, CPU timing can shift by up to 0.75 µs relative to the raster).
- **Snapshot loading edge cases:** The loader handles up to 128 KiB of RAM and rejects truncated dumps or incomplete v3 chunks. Because writes apply as the file streams in, an interrupted or rejected transfer leaves partial state in RAM; reload a complete snapshot to recover.
- **Disk formatting capacity:** Formatting a disk from the CPC works and writes to the `.DSK` image, but MiSTer cannot grow a file. A new format must fit within the tracks and capacity the image already has (standard 40-track images accept DATA, SYSTEM and IBM formats; larger formats need one of the included [blank disks](../README.md#blank-disks)). A track that does not fit reports as write-protected.
- **Tape loading:** `.CDT` support handles standard loading up to 3.5 MiB without seek or rewind.

If you encounter a reproducible bug, please open an [issue](https://github.com/renaudguerin/Amstrad_MiSTer/issues) with the release or commit, machine model, disk or cartridge, settings, steps to reproduce, and a screenshot or photo where useful.
