# Hardware evidence

Timing rules in the RTL that were verified on an original machine, or that remain inferred, carry a marker with an ID. Each ID matches a heading in one of these pages:

- [Classic CPC](classic.md): CRTC types 0, 1, 2 and 4, the 40010 and 40007 Gate Arrays, the floppy disc controller, the CTM-644 monitor model and shared motherboard logic.
- [Plus and GX4000](plus.md): the 40489 ASIC, sprites, interrupts, DMA and cartridge bus.

Each entry records what was measured, which machine ran it, which diagnostic program produced it, which simulation bench replays it, and what remains open.

## Markers

```verilog
// HARDWARE VERIFIED [C0-EXAMPLE]: the rule in one sentence (ACCC §x.y p.n).
// MODEL LIMIT [C0-EXAMPLE]: what is inferred, in one sentence.
```

- `HARDWARE VERIFIED` means the behaviour was directly observed on an original machine.
- `MODEL LIMIT` means more than one mechanism fits the available data and the RTL implements the simplest one.

ACCC section and page numbers refer to the French edition of Longshot's *Amstrad CPC CRTC Compendium* (v1.11).

## Sources

Evidence consists of photographs and videos captured on original machines, plus the reference photographs published with Logon System's [SHAKER test suite](https://shaker.logonsystem.eu/). Filenames such as `IMG_4551.HEIC` and paths under `local/captures/` identify originals kept in the maintainer's private archive (contact the maintainer if you need copies). Diagnostic probe programs live in `scripts/diagnostics/`. Under each entry, **Replayed by** runs the exact probe program or register sequence in simulation, while **Tested by** checks the rule directly.
