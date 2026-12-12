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
`MODEL LIMIT` marks an inferred rule and its scope. See the
[hardware evidence policy](../AGENTS.md#preserve-hardware-evidence)
and the [40010 circuit and timing investigation](ga40010.md).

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

The core's header extension uses `E8–EB` for `MiST`, `EC` for the
extension version, `ED` for the CPU's M1/T1 lead in master clocks and
`EE–FF` followed by `B8–CF` for extra state. The top three bits of `CF`
identify the video profile. Values 0, 1 and 2 match the corresponding
classic CRTC type. Value 3 means classic Type 4 and value 4 means
Plus/GX4000. The standard CRTC field at `A4` still reports 4 for Type 4
and 3 for Plus/GX4000. A valid extension supplies the CPU lead on any
profile. The CRTC and Gate Array use the extra state only when the profile
matches. A foreign v3 file or a mismatched profile seeds video from standard
SNA fields, which cannot recover all phase, address history or field parity.

For Type 4 and Plus/GX4000, bit 5 of byte `C0` records a mode change
waiting for the video decoder on the next master clock. Older saves left
this bit clear. If saved on that exact edge, they can resume with the
previous display mode until the next mode transfer.

[Header decoder](../rtl/plus/plus_sna_header.v) ·
[Profile selection](../rtl/Amstrad_motherboard.v)
