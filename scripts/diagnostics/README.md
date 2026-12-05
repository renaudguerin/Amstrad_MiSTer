# Diagnostic fixtures

These small source fixtures exercise timing boundaries used by the public simulation benches. The classic B25 and Plus PA7 probes check CPU, Gate Array and ASIC interactions; the Plus hardware probes provide reproducible inputs for associated tests.

Run the relevant target through `python3 sim/select_tests.py --run` or consult [sim/TESTS.md](../../sim/TESTS.md) for a specific bench. A passing fixture verifies its stated boundary, not overall software compatibility.

## FDC read/reset probe

Build the standalone 6128 Plus cartridge and its distinctly named input disk:

```sh
python3 scripts/diagnostics/fdc_read_probe.py --disk rtl/u765/test.dsk \
  --output-dir output_files/fdc-read-probe --hold-active
```

Mount `fdc-read-probe-media.dsk` in drive A, then cold-boot
`fdc-read-probe.cpr`. No keypress or firmware is needed. The probe starts the
motor, selects non-DMA operation, recalibrates to track 0, and issues
`46 00 00 00 41 02 41 1e ff`. It uses 512 unrolled status/INI service blocks without screen updates, compares
all 512 bytes with the input EDSK's C0/H0/R41/N2 payload, and displays hexadecimal
read/mismatch counts, first mismatch offset (`FFFF` means none), the last MSR,
and seven raw result bytes (`ST0 ST1 ST2 C H R N`). Missing data counts as a
mismatch; missing results remain `--`. Polling is bounded and error stage/code
are visible. PASS scores the payload and receipt of seven result bytes; it does
not assert particular status/CHRN values at the disputed automatic EOT boundary.

The optional `fdc-read-probe-hold-active.cpr` waits to observe MSR high nibble
`F0`, then consumes no data. It displays live MSR, a progressing sample counter,
and a sticky `LEFT F0 EVER` flag. A physical FDC may overrun during this pause.
After 65,535 samples it explicitly changes to `MONITOR STOPPED`; that screen is
a final sample, not evidence of current activity. Reset/reload the normal CPR
for the fresh-read check. Neither variant proves host ACK quarantine.

The generator writes a byte-identical disk copy, extracted expected-sector
file, assembler listings/symbols, and JSON recording media/sector/artifact
hashes and sector offset. Cartridge code runs in RAM `8000` below `BE00`, uses
`2000-21FF` for data and a `BFF0` stack, and owns a Mode 2 screen at `C000`.
Assembly/layout checks alone do not qualify cold-boot or original-machine FDC
behavior; those require separate emulator/hardware evidence.

## PA8 DMA enable aperture and IC116 acknowledge probe

```sh
python3 scripts/diagnostics/pa8_dma_aperture.py
```

The cartridge is for an original 6128 Plus, 464 Plus or GX4000. It runs two
self-labelled pages; photograph each when its status line reads `DONE`, then
press a key to advance.

- **Page 1** writes DCSR at −2 to +2 characters around the dead cycle after
  HSYNC (Sonic GX's `&6C0F` write at C52). It reports the raster line and
  character of the first DMA interrupt, with steady pre-enabled and PAUSE
  controls.
- **Page 2** times Sonic's `EI; LD A,&97; LD (&B803),A` across L255/C63 to
  L256/C0, with code at A13=0 and A13=1. It reports which IM2 vector (06 or
  the IC116 split 04) the Z80 took.

Each page prints the production RTL prediction. Results resolve whole
characters (1 µs), not sub-character bus phase.

### Original CPC 6128 Plus result (2026-12-05)

The V1 cartridge (sha256 `ae192bdb…9fb2d`) ran on an original CPC 6128 Plus.
Every row was stable: `DF=00 RP=08 FL=00`. The private photographs are
`local/captures/pa8-dma-aperture-probe/hardware-6128plus-2026-12-05/`
`IMG_4389` (page 1) and `IMG_4390` (page 2).

- **Page 1:** the steady controls matched V1's prediction: DMA1 and DMA2
  +3 µs, both channels +4 µs, PAUSE one line later (+68 µs). A DCSR enable
  written at C50 to C53 started both lists on the current line. One written at
  C54 started them on the next line. V1 predicted the jump one character
  earlier, at C52 to C53. The DMA1, DMA2 and PAUSE rows at C53 also stayed on
  their current-line results.
- **Page 2:** every row matched V1's prediction. Sonic's sequence and the
  `LD (DE),A` control split to vector 04 at A13=0. A13=1, `HALT` and `NOP`
  took 06. DCSR read 80 in every handler.

The RTL now selects DMA channels during the first fetch cycle and reproduces
both pages. `make -C sim/plus pa8-dma-aperture` asserts every photographed
field. It runs the V1 bytes; page 2 uses the same program built with
START_PAGE=1. The default build is V2, which differs only in its header text:
version and the page-1 prediction (sha256 `88f7392a…f6b44e`). The confirmed
rules are marked `HARDWARE VERIFIED` in `rtl/plus/asic_dma.v` and at the IC116
acknowledge shaping in `rtl/Amstrad_motherboard.v`. The sub-character instant
at which channels are qualified remains a MODEL LIMIT.

## PA9 DMA enable write-phase probe

```sh
python3 scripts/diagnostics/pa9_write_phase.py
```

PA9 is PA8 with a different first page; page 2 repeats PA8 page 2. PA8 page 1
established on an original 6128 Plus that `LD (&6C0F),A` enabling DMA at C53
starts the lists on the current line and at C54 on the next. That instruction
writes early in its 1 µs bus slot. PA9 page 1 enables DCSR=&06 with three write
shapes and sweeps each across the boundary:

- `NN`: `LD (&6C0F),A`, the PA8 baseline (C53, C54).
- `HL`: `LD (HL),A`, a mid-slot write (C51–C55).
- `IX`: `LD (IX+0),&06`, whose write follows a 5-T cycle and lands late in
  the slot, like `PUSH` (C50–C56). `PUSH` itself would need SP inside the
  ASIC page while interrupts are live.

Row labels give the character of the write M-cycle by CPC NOP counting, on the
PA8 scale. `LN` +0 means the lists started on the enable line. The three REF
rows calibrate `DT`: an `IX` row reads one microsecond lower in `C0` and `DT`
because the 4-byte instruction takes 6 µs.

### Original CPC 6128 Plus result (2026-12-05)

The V1 cartridge (sha256 `1227d4f5…e0e2c3`) ran on an original CPC 6128 Plus.
Every row was stable: `DF=00 RP=08 FL=00`. The private photograph is
`local/captures/pa9-write-phase-probe/hardware-6128plus-2026-12-05/IMG_4391`.

All three shapes caught the enable through a C53 write M-cycle and missed it
from C54: `NN` C53 and `HL` C51–C53 gave +4 µs, `NN` C54 and `HL` C54–C55
+68 µs; `IX` C50–C53 gave +3 µs and `IX` C54–C56 +67 µs. The `IX` write
strobe of C54 begins inside the first fetch cycle and ends after it, so the
channel set is not taken from the first strobe clock. The RTL stores the DCSR
enable bits when the write strobe ends (`rtl/plus/asic_regs.v`), and
`make -C sim/plus pa9-write-phase` asserts every photographed field.
