# Simulation tests

The repository has Verilator benches for the classic CRTC, Gate Array, Plus ASIC, motherboard and output path. Some slow production CPU and VHDL benches need GHDL or extra build time. Test names, covered paths and tiers are indexed in [TESTS.md](TESTS.md).

Requirements: Verilator 5+, GNU Make and a C++17 compiler. On macOS, `brew install verilator` provides Verilator.

Run `make -C sim check-verilator-version` to compare your local release with
the CI pin. Lint also warns on a mismatch. To update CI, change the release
and its peeled Git commit together in [the installer](../scripts/ci/install-verilator.sh).
Both hosted jobs use that pin. Changing the installer invalidates their cache.

```sh
python3 sim/select_tests.py --check  # validate the test index
python3 sim/select_tests.py --run    # run benches selected by changed files
make -C sim crtc-test               # classic CRTC pin suite
make -C sim                         # all fast benches
make -C sim lint                    # Verilator lint
make -C sim full                    # all fast benches plus the Plus slow suite
make -C sim production-t80-test     # production CPU suite (GHDL and sjasmplus)
```

The production CPU suite uses sjasmplus 1.24.0 for the CPC 664
[Z1 and Z1L disk replays](../scripts/diagnostics/README.md#cpc-664-r4-rematch-during-vertical-adjustment),
the [CRTC LAB Type 0 replay](../docs/evidence/classic.md#c0-r6-skew),
and the [GX4000 sprite cartridges](../scripts/diagnostics/README.md#gx4000-sprite-attributes).
CI builds it with `USE_LUA=0`. For a local run, put `sjasmplus` on PATH.

Behaviour changes require a deterministic test that fails before the fix and passes after it. Derive expected results from hardware or a cited primary source, not simulator output. The French Amstrad CPC CRTC Compendium is the written reference for classic CRTC rules; hardware observations outrank it.

The Type 1 VSYNC tests that depend on the middle of a line use the board's
64 clocks per character. A shorter character can miss the comparison between
the R8 write and the PPI read on [disk 3](../docs/evidence/classic.md#c1-mid-vsync-r8).

## Comparing classic CRTC revisions

`make -C sim soak` checks the [current golden](soak-golden-history.md).
`make -C sim soak-compare SOAK_REF=<commit>` builds a second model from Git
and stops at the first differing type, character, clock phase and packed
output word. The default reference is the last revision before the test
conversion. Only the comparison needs that history. Use a reference with
the same CRTC ports and the original three RTL filenames.

Each chip runs separately with its type fixed. In a 64-clock character,
the classic Gate Array drives CLKEN at phase 0 (S=03) and nCLKEN at
phase 44 (S=E0), eleven 16 MHz steps later. The production T80 fixture
checks that OUTI releases before nCLKEN. It shows OUT (C),r starting
at phase 9 and OUTI at 57, both ending at phase 33 of the following
character. The latter presents WRITE_HELD through phase 0, then ENABLE.
The soak drives these strobe shapes with fixed-seed data and idle times.
Some phase-9 data writes repeat without a register select, with starts
4–7 characters apart. In the T80 fixture, OUT (C),C followed by zero to
three NOPs and OUT (C),D gives those four intervals. The soak itself
does not execute instructions. The synthetic direct-pin vectors isolate
individual comparator edges with enables at ticks 0 and 8 of 16, except
for the HSYNC reset-release and t33 terminal tests, which use the board
clock and place the direct R3 store at +9.

Both legacy register-only loads and v3 restores follow owner reset and
apply on CLKEN (rtl/sna_apply.v). For v3, take the reference chip’s
post-tick snapshot outputs and replay the same image on both chips. The
single-model hash uses its own outputs. A production save reads the sync
flags a few clocks later (rtl/sna_save_capture.v).
Header AD holds the adjustment raster on Type 0 and C5 on Type 1.
The Type 0 interlace VSYNC pin comes from PPI B separately from the
logical pulse. This checks agreement across revisions. The directed
restore and motherboard tests check continuation against a running chip.

Immediately before every rising system clock, the soak compares four
64-bit words in order and folds each into the rolling hash.

1. MA, RA, HSYNC, HSYNC_RESTART, VSYNC, DE, FIELD, FRAME_FIELD and
   CURSOR, followed by DO outside writes and a selected-read bit. The
   motherboard ANDs DO onto the CPU bus even during memory accesses.
   Both status and data reads stay asserted across all 64 phases.
2. SNAP_ADDR, SNAP_HCC, SNAP_ROW, SNAP_LINE, SNAP_C5, SNAP_IN_ADJ,
   SNAP_HSC, SNAP_HSYNC, SNAP_VSYNC_R and SNAP_VSW_ELAPSED.
3. SNAP_REGS bits 63 through 0.
4. SNAP_REGS bits 127 through 64.

This compares behavior on the exercised inputs. The hardware replays and
directed vectors decide correctness. Explain any intentional difference
in the history before changing SOAK_EXPECT. To print a candidate hash
without checking it, run `make -C sim soak SOAK_EXPECT=`.

`make -C sim emu-lint` elaborates the core top with the production Verilog
hierarchy. The VHDL and clock primitives use interface stubs.
Implicit and undriven nets are fatal, with named waivers in the imported
HPS source. The keyboard and HQ2x leaves have scoped procedural-wire
waivers. The full log is in `sim/obj_dir/emu_lint/lint.log`.

## Capture a Plus cartridge with the production Z80

Build the D5 fixture with GHDL and Verilator, then give it a CPR and a fresh
output path.

```sh
make -C sim/plus d5-boot-build
sim/plus/obj_dir/d5_boot/d5_boot --capture-cpr game.cpr --frames 1 --output frame.txt
```

The fixture defaults to a 6128+. Append `--model 464+` or
`--model GX4000` to boot the same cartridge on another Plus model.
`--model 6128+` selects the default explicitly. The stream identifies
the model used for the capture.

The fixture records up to 16 complete video fields after discarding two
warm-up fields. It writes 64 MHz samples with raw and selected timing, RGB,
and VRAM data. The header identifies the translated T80pa and production clock
divider. The fixture supplies simulated memory, leaves keyboard input idle,
and samples the motherboard's video output.
Require a `frame_summary` for each requested field. A timeout can leave a
partial capture that needs a fresh output path for the next run.

Append `--settle-ms 2000` to the command above for a cartridge whose
setup takes longer than the default sync wait. The delay is emulated time after
cartridge apply and before sync acquisition and the two warm-up fields.
The stream records the requested delay. The option accepts 1–16,000 ms
and defaults to no extra delay.

Render a complete field from either capture command with Python and Pillow.
The input can be plain text or gzip-compressed text.

```sh
python3 sim/plus/render_capture.py frame.txt field.png
```

The default is the first field. Select another with `--frame N`, counting
from zero.

Each row starts at a selected HSYNC rise. The PNG samples every four
master clocks and pads shorter rows with black. It uses the recorded
field and requires its summary. The result is a raw raster of the core
output. Display scaling and CRT response belong to other tools.
