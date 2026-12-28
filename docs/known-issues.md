# Known issues

The core remains experimental. The [latest release](https://github.com/renaudguerin/Amstrad_MiSTer/releases) is the recommended starting point; unreleased commits can behave differently.

- Classic CPC: some CRTC timing tricks and SHAKER cases still differ from original hardware. Passing simulation is not a claim of complete hardware accuracy.
- Plus/GX4000: most tested commercial games are playable, but advanced demos and some timing-sensitive effects still have visual or behavioural faults.
- Snapshot loading uses the first 128 KiB of a standard memory dump. A classic 464 or 664 image that requests the 128 KiB bank after writing RAM to another bank cannot be restored in one pass. The loader rejects that order. It rejects short memory dumps and incomplete v3 chunks, including partial chunk headers. It ignores private data after a v1 or v2 memory dump. A reset during loading discards the rest of the transfer. Rejection and reset cannot undo RAM or ASIC writes already issued. Reload a complete snapshot to recover.
- Snapshot saves go to DDR3. [Getting the file](README.md#snapshots) needs a Main with Amstrad snapshot support or the host tool. Snapshots leave out ROM and cartridge images, so use the same firmware, expansion ROMs and cartridge when restoring.
- Snapshots use standard SNA v3 fields. The first frame can differ while the video address history rebuilds. Interlace field phase and the CRTC 3 sixteen-frame status bit restart at their power-on phase and can stay offset.
- For raster-sensitive programs, save and reload at **Original** speed. In **Fast**, the CPU can resume up to three T-states (0.75 µs) later relative to the picture because SNA v3 omits the CPU position within a character. A save retried during Plus sound DMA can add further delay.
- A CPC program can format a track only if the new layout fits in the space that the DSK file already gives that track, because MiSTer cannot enlarge the file. A 40-track image with nine 512-byte sectors per track takes the DATA, SYSTEM and IBM formats. Ten sectors per track, or tracks beyond the last one, need an image with room for them, such as the [blank disks](../README.md#blank-disks). A refused format reports a write-protected disk.
- CDT tape support is basic and has no seek or rewind.

For a reproducible issue, report the exact release or commit, machine model, disk or cartridge, settings, expected and observed result, and a photograph or capture where useful.
