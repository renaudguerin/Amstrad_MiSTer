# Documentation

- [Build the core](building.md)
- [Roadmap](roadmap.md)
- [Known issues](known-issues.md)
- [Simulation and tests](../sim/README.md)
- [Credits and attribution](../CREDITS.md)

The current code and tests are the source for implementation details.
CRTC behaviour claims cite Longshot's Amstrad CPC CRTC Compendium.
Original hardware observations take precedence.
[CRTC Compendium](https://shaker.logonsystem.eu/)

In RTL and tests, `HARDWARE VERIFIED` names an observed result.
`MODEL LIMIT` marks an inferred rule and its scope. Each marker's ID
leads to the [hardware evidence](evidence/README.md) behind it. See also the [40010 circuit and timing investigation](ga40010.md).

## Snapshots

Use **Load snapshot** to read an SNA file. On a running classic CPC, a v3
snapshot identifying a Plus computer or GX4000 selects that model. A
running Plus machine keeps its model. Apply the intended classic CRTC
before restoring a classic image. Supply the same firmware and expansion
ROMs. For a Plus image, apply its model and load its cartridge first.

**Developer → Save snapshot** publishes a v3 image to DDR3. The
[host reader](../scripts/hardware-loop/sna_pull.py) copies it out over SSH.
The image contains a 256-byte header, 64 or 128 KiB of RAM and, on Plus
and GX4000, a `CPC+` chunk. [Restore limits](known-issues.md)

Saves and restores use only the standard v3 fields: the v1 registers,
the runtime counters and flags at `A9`–`B4`, and the `CPC+` chunk. The core
writes no private data, so other emulators read its images and it reads
theirs the same way. Restore loads each field into its owner on one
character edge and starts hidden state at reset or idle. The display may
differ from an uninterrupted run during the first frame only.

[Header decoder](../rtl/plus/plus_sna_header.v) ·
[Profile selection](../rtl/Amstrad_motherboard.v)
