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
`MODEL LIMIT (B26)` marks an inferred rule and its scope. The classic
Gate Array uses the decap-derived circuit as its topology and phase
reference. The FPGA video serializer also includes a behavioural
adaptation. [Evidence policy](../AGENTS.md#preserve-hardware-evidence) ·
[Gate Array lineage](../CREDITS.md)
