# Hardware evidence

Each timing rule in the RTL that was settled on an original machine, or that
is still inferred, carries a short marker with an ID. The ID is a heading in
one of these pages:

- [Classic CPC](classic.md): CRTC types 0, 1, 2 and 4, the 40010 and
  early Gate Arrays, the floppy disc controller, and the board around them.
- [Plus and GX4000](plus.md): the 40489 ASIC.

An entry records what was measured, on which machine, with which test program,
and which simulation test replays it. It also states what the measurement
leaves open.

## Markers

```verilog
// HARDWARE VERIFIED [C0-EXAMPLE]: the rule in one sentence (ACCC §x.y p.n).
// MODEL LIMIT [C0-EXAMPLE]: what is inferred, in one sentence.
```

`HARDWARE VERIFIED` means that an original machine showed this result.
`MODEL LIMIT` means that the observations allow more than one mechanism and the
RTL implements the simplest one that fits them. ACCC section and page numbers
refer to the French edition of Longshot's *Amstrad CPC CRTC Compendium*, v1.11.

## Sources

Evidence is a photograph or video of an original machine, or a reference
photograph published with the [SHAKER tests](https://shaker.logonsystem.eu/).
File names such as `IMG_4551.HEIC` and paths under `local/captures/` identify
originals in the maintainer's private archive. They are not in this repository.
Ask the maintainer for a copy if you need one. The probe programs that produced
them are in `scripts/diagnostics/`. Each entry lists its simulation tests:
"Replayed by" runs the same program or register sequence, and "Tested by"
checks the rule only.
