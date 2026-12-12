# Roadmap

This fork has two main tracks:

1. Improve classic CPC CRTC types 0 and 1, especially timing behaviour exposed by real hardware and SHAKER tests.
2. Complete Plus and GX4000 compatibility, including ASIC video, audio DMA, cartridge and snapshot behaviour.

Refine the two experimental classic hardware profiles:

- **CRTC2 (Motorola MC6845).** Verify vertical adjustment, interlace and
  mid-frame register writes through the 40010 Gate Array path.
- **CRTC4 (Amstrad 40226).** Verify the cost-reduced CPC's integrated video
  and bus timing with SHAKER and original hardware. Share ASIC timing where
  the chips agree.

Cross-cutting work includes reproducible simulation, build and timing checks, and checking important fixes on hardware. Features move into releases after their relevant checks; [known issues](known-issues.md) describes current user-visible limits.
