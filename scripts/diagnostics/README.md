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

## PA10 Plus DMA phase and boundary probe

```sh
python3 scripts/diagnostics/pa10_dma_probe.py
```

Cold-boot the default cartridge on a CPC 6128 Plus. Photograph all three
pages when `DONE` appears. Use a key or joystick fire to advance, with a
release between pages. Each cell reports the first of eight trials and
`DF`, the number of subsequent trials that differed. A usable control or
discriminator should have `DF=00`. The `REF` rows record the programmed
raster interrupt's stacked PC and DCSR, using the same three instruction
shapes as PA9. They should show DCSR `80`, equal PCs for NN and HL, and an
IX PC one byte lower.

The write M-cycle character labels use the PA9 scale. Trials anchor to
`PRI=2,50,...,242` in steps of 48 lines, with the test at anchor +8
(called L10). The same CRTC timing applies to every anchor. Values on
screen are hex apart from the CPU phase labels and the CRTC setup. DMA
observations exclude the DCSR raster status bit and retain the enable and
pending interrupt bits. The two signature pages sample and clear flags
once per line with interrupts disabled. Each flag belongs to the
preceding HSYNC's iteration.

| Page | Rows to compare | What the values distinguish |
| --- | --- | --- |
| 1. SAR | `OLD ONLY`, `NEW EARLY`, `TWO INTS` and NN/HL/IX C50–C56 | `41 00 00 00` means the new INT fetched on L10 and advanced to STOP. `01 41 00 00` means the first new INT fetched on L11. `41 41 00 00` means the same new INT ran twice in a sweep row. The separate two-INT control checks that two successive flags survive observation. A missing INT or a different STOP line is also visible. |
| 2. PPR launch | `LAUNCH OLD`, `LAUNCH NEW` and LAUNCH NN/HL/IX C50–C56 | PPR0 changes from 03 to 07 while PAUSE 2 starts. A match to NEW means the first interval loaded the new PPR. A shorter result can identify a live truncation after PAUSE began. The two baselines give the full old and full new intervals. |
| 2. PPR live | `LIVE OLD`, `LIVE EARLY` and LIVE NN/HL/IX C50–C56 | PAUSE 1 is already active. `LN=0000` marks an advance on the write line, `0001` an advance on the next line. A result at the OLD baseline means the old iteration continued. C50–C52 separate the three strobe shapes around the raw HSYNC. |
| 3. Channel qualification | `1+2` and `0+1`, especially `ADD C54` versus `BOTH EARLY`, `ADD C53` and `SOLO C54` | The new channel's first INT flag in L0 with the other channel already running supports per-channel late capture. Its flag first appearing in L1, as in SOLO C54, supports a shared C53 cutoff. The steady flag also shows whether the existing channel is affected. |
| 3. STOP | `STOP ONLY` and the NN/HL/IX C53–C57 sweep, with `PLAIN STOP` and `PLAIN IX C55` controls | `40 00 00 00` means STOP leaves DMA0 disabled. `41 40 00 00` means the write leaves DMA0 enabled after the first STOP and the second word executes on L11. The plain STOP rows check the outcome without the first word's INT bit. |
| 3. INT/W1C | `NN C54 BEFORE`, `IX C55 OVERLAP` and `NN C55 AFTER` | The write clears INT with `41` and keeps channel 0 enabled until its next-line STOP. A first sample of `41` means the INT flag survived. `01` means it was cleared or suppressed. The before and after writes calibrate the ends of the overlap case. |

The separate B20 cartridges cover PAUSE and REPEAT counts, DCSR pending
and readback, INT versus W1C, and interior live PPR writes. B20COLLIDE's
list runs PAUSE 3, INT, then STOP on the following line. Its W1C sweep
brackets INT. PA10 adds an IX write whose strobe spans INT and a separate
sweep of enable writes around STOP.

The STOP sweep measures whether a CPU write straddling STOP leaves the
channel running. The same final state can result from a level-sensitive
re-enable or a store on write release. Software at character resolution
cannot see a one-master-clock clear/re-enable pulse or identify the exact
qualifying clock inside C53. The production trace can confirm strobe
overlap for this cartridge.

To replay a page on the production T80/ASIC simulation, build it with
`--start 0` through `--start 2` and pass its CPR to
`plus_hw_probes_sim IMAGE PREFIX 500 --overlap --records=64`. Add
`--contend` to exercise the late-enable rows with forced SDRAM contention.
The default cartridge starts at 0. The other two images change only the
start-page byte. The fixture writes a PPM capture, a timing trace and a
JSON result record. Decode a JSON record using:

```sh
python3 scripts/diagnostics/pa10_dma_probe.py --start 2 --decode PREFIX-overlap-results.json
```

The page tables and decoder share their row descriptors. The simulator
captures are predictions for the eventual hardware comparison.

## Keyboard input during a Plus cartridge replay

The production T80 probe runner accepts `--tap=FRAME:HEX` after the
frame count and any acquisition mode. FRAME counts VSYNC rising edges
from 1. HEX is the unextended Set 2 make code. A bare decimal frame
still taps Space. Each key stays down for three frames, so start taps
at least four frames apart.

```sh
plus_hw_probes_sim IMAGE.cpr PREFIX 300 --tap=45:2d 176
```

This presses R at frame 45 and Space at frame 176. Allow time for the
guest to finish drawing before interpreting the captured raster.
