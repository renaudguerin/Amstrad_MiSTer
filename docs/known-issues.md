# Known issues

The core remains experimental. The [latest release](https://github.com/renaudguerin/Amstrad_MiSTer/releases) is the recommended starting point; unreleased commits can behave differently.

- Classic CPC: some CRTC timing tricks and SHAKER cases still differ from original hardware. Passing simulation is not a claim of complete hardware accuracy.
- Plus/GX4000: most tested commercial games are playable, but advanced demos and some timing-sensitive effects still have visual or behavioural faults.
- Snapshot loading uses the first 128 KiB of a standard memory dump. A classic 464 or 664 image that requests the 128 KiB bank after writing RAM to another bank cannot be restored in one pass. The loader rejects that order. It rejects short memory dumps and incomplete v3 chunks, including partial chunk headers. It ignores private data after a v1 or v2 memory dump. A reset during loading discards the rest of the transfer. Rejection and reset cannot undo RAM or ASIC writes already issued. Reload a complete snapshot to recover.
- Snapshot saves go to DDR3. The [host tool](README.md#snapshots) retrieves the file. Snapshots leave out ROM and cartridge images, so use the same firmware, expansion ROMs and cartridge when restoring.
- Snapshots carry only the standard SNA v3 state. After a restore the first frame can differ from an uninterrupted run: the byte in flight is dropped and video address history restarts from the restored counters. Later frames match, except for state v3 has no field for: the interlace field phase and the CRTC 3 sixteen-frame status bit restart from their power-on phase and stay offset. Only software that depends on those phases can tell.
- CDT tape support is basic and has no seek or rewind.

For a reproducible issue, report the exact release or commit, machine model, disk or cartridge, settings, expected and observed result, and a photograph or capture where useful.
