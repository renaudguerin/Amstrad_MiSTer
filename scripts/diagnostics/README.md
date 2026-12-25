# Diagnostic fixtures

These small source fixtures exercise timing boundaries used by the public simulation benches. The classic B25 and Plus PA7 probes check CPU, Gate Array and ASIC interactions; the Plus hardware probes provide reproducible inputs for associated tests.

Run the relevant target through `python3 sim/select_tests.py --run` or consult [sim/TESTS.md](../../sim/TESTS.md) for a specific bench. A passing fixture verifies its stated boundary, not overall software compatibility.

Keep exploratory probes in the private development checkout. Add their sources here when a public regression needs them.

## GX4000 sprite attributes

[plus_sprite.asm](plus_sprite.asm) builds the two original cartridges
for [ASIC-SPRITE-ROW](../../docs/evidence/plus.md#asic-sprite-row).
YROW changes Y over contrasting stripes. MAG changes height above
and width below. Run at normal speed. No red should show
through the centre. The wide sprite covers its right rail but leaves
the gap to the right control clear.
The [replay](plus_sprite.py) checks the fixed colours and requires
one phase per frame for the entire 13 µs loop.

[XMOVE](plus_xmove.asm) changes three sprite registers in one 26 µs loop.
**HARDWARE VERIFIED [ASIC-SPRITE-ROW]** On a GX4000 (25 December 2026,
IMG_5367–5369), moving X between 280 and 288 switches the stripe pattern
within a line in both directions. No red gap is visible in the 56-dot
overlap. Below, vertical magnification changes about four 16 MHz dots
later than Y. The 6 µs between writes accounts for the 96 dots between
panels, so the remaining offset measures the relative delay.

**MODEL LIMIT [ASIC-SPRITE-ROW]** The replay checks every dot against
the live X position, including both wings, and takes the lag as exactly four
dots for both source colour (lines 4–31) and coverage (32–63). The photos
cannot resolve a single missing dot or establish the exact X delay.
X and Y/M therefore get separate results and free starting phases.
Each must fit the whole frame, including the fixed controls, rails and
rulers. One line advances the loop by 1024 mod 416 = 192 dots.

[XENTRY](plus_xentry.asm) moves a 4× sprite between X=376 and 344.
**HARDWARE VERIFIED [ASIC-SPRITE-ROW]** On a GX4000 (25 December 2026,
IMG_5370), five lines in the right window start red, turn blue before
halfway and turn white at dot 32. The sprite first appears after the
beam has passed its new X. In the second half, where both positions
cover the beam, ten colour changes agree with Y to about one dot.

**MODEL LIMIT [ASIC-SPRITE-ROW]** The replay takes the delays as equal.
The Y stores follow X by 48 dots and the Y window is 160 dots to the
left, one 208-dot loop in total. Matching the striped key means Y=80.
Fit that pattern over 60 lines and use its phase for every X dot.
For moves to 344 at dots 8–24, check red at 3–6, blue at 25–28 and
white at 40–55. Compare both directions of X against Y on separate
lines with colour changes at dots 40–56. The rails, rulers, centre
strips and guard must also match.

```sh
# From the project root, with sjasmplus and GHDL on PATH.
(
set -e
out=$(mktemp -d)
sjasmplus --raw="$out/YROW.CPR" scripts/diagnostics/plus_sprite.asm
sjasmplus -DMAG --raw="$out/MAG.CPR" scripts/diagnostics/plus_sprite.asm
sjasmplus --raw="$out/XMOVE.CPR" scripts/diagnostics/plus_xmove.asm
sjasmplus --raw="$out/XENTRY.CPR" scripts/diagnostics/plus_xentry.asm
make -C sim/plus d5-boot-build
for probe in YROW MAG XMOVE XENTRY; do
    sim/plus/obj_dir/d5_boot/d5_boot --capture-cpr "$out/$probe.CPR" \
        --model GX4000 --frames 1 --settle-ms 250 --output "$out/$probe.raw"
    python3 scripts/diagnostics/plus_sprite.py "$probe" "$out/$probe.raw"
done
)
```

The XMOVE cartridge used on the GX4000 has SHA-256
`9374afad2a586e47fd4834ba0ae1af944ef5342fad5e1e18d1021cb5ea438486`.
The XENTRY cartridge has SHA-256
`8802d41746d62f20d25637224779476b983404cef21480bfdd5f172564c11bd9`.

## CPC 664 R4 rematch during vertical adjustment

`make -C sim classic-r4-rematch-test` assembles Z1 and Z1L from
[classic_r4_rematch.asm](classic_r4_rematch.asm) with sjasmplus and checks
both binaries against the programs extracted from PACK.DSK. The production
T80 starts each at &1000 and reads VSYNC through the PPI. Z1 tests when a
write to R4 can still advance the row. Z1L checks that restoring R4 after
C9 has passed R9 leaves the R5 endpoint intact.

## CPC 6128 CRTC1 RFD OUTI aperture and parity

`make -C sim classic-rfd-aperture-test` assembles RFDTEST (`ARM_DELAY=5506`)
and RFD1 (`ARM_DELAY=5505`) from
[classic_rfd_aperture.asm](classic_rfd_aperture.asm) with sjasmplus and checks
both binaries against the programs extracted from PACK.DSK (`V2`/`V1`). The
production T80 runs both `CASE=0` (green control) and `CASE=1` (red even-raster
`R8=3->0` toggle before the first save) on CRTC1. RFDTEST arms at `C0=63`.
The bench checks a blank 4/1 (`MA=30a0`), the left bar on 4/2–7 (`3000`)
and both bars on 5/0 (`3028`). RFD1 misses at `C0=62`, so both windows
stay black (`30a0` then `30c8`). See [C1-RFD-PARITY](../../docs/evidence/classic.md#c1-rfd-parity)
for the film measurement and the inferred reload timing.

## Gate Array screens B40, B40D, B40P and OUTI

`make -C sim classic-ga-464-test` runs [ga_464.py](ga_464.py), which assembles
the four programs from [ga_464.asm](ga_464.asm) with sjasmplus and checks
them against the digests of the programs photographed on original machines.
Each B40 test line has an extra HSYNC in the middle of the picture and a mode
change inside it. The first dots after that pulse show which bits of the byte in
flight survive the change, and which pen they select. B40 uses coloured inks,
B40D and B40P light one dot at a time.

OUTI stays in Mode 2. It compares an ordinary end, a write of the same width
and cuts by `OUTI` and `OUT (C),r` on a 464 and a 664. Use
`GA_464_STRICT=1 make -C sim classic-ga-464-test` to fail on the two known
[464 differences](../../docs/evidence/classic.md#ga-early-release) as well.

## GASTOCK on the 464, 664 and two 6128s

`make -C sim classic-gastock-test` rebuilds [GASTOCK](gastock.asm) with
[gastock.py](gastock.py) and sjasmplus. The same CPU instruction cuts HSYNC
with the Gate Array sync closed and open. A white guide in each band lets
the test compare the first visible step even when the band moves. The
[hardware readings](../../docs/evidence/classic.md#ga-blank-release)
also cover the R15 readback, two mode bars and light at a sync restart.
Set `GASTOCK_STRICT=1` to fail on known differences.

## GAIN, a read at a Gate Array address

`make -C sim classic-ga-read-test` assembles [gain.asm](gain.asm) with sjasmplus
and checks it against the digest of the program photographed on a CPC 6128
and a CPC 464. The production T80 reads PPI port C at &76xx, which also selects the Gate Array. The
inks show which byte the Gate Array took. See
[GA-READ-BUS](../../docs/evidence/classic.md#ga-read-bus).

## CRTCIN, reads at the CRTC's write ports

`make -C sim classic-crtc-read-test` assembles [crtcin.asm](crtcin.asm) with
sjasmplus and checks it against the digest of the program photographed on two CPC
6128s. The production T80 reads &B4xx, &B5xx and &BDxx, then reads back the CRTC
register to show which byte the chip took. See
[BOARD-CRTC-READ-BUS](../../docs/evidence/classic.md#board-crtc-read-bus).

## CRTC 0 and CRTC 1 open questions on one disk

```sh
python3 scripts/diagnostics/crtc_probe_batch.py OUTPUT_DIRECTORY
```

The script builds `CRTCPROB.DSK` from
[crtc_probe_batch.asm](crtc_probe_batch.asm) with sjasmplus. `RUN"C` starts it
on an original CPC. It finds the CRTC type, measures for up to two minutes, and
prints two pages for CRTC 0 or one page for CRTC 1. An original CPC 664 and an
original CPC 6128 ran it on 2026-12-22. The results are in
[the evidence notes](../../docs/evidence/classic.md), listed for CRTC 0 under
`C0-PROBE-BATCH`.

Each row shows 16 VSYNC samples, the line of the next VSYNC, the number of
repeats that differed, and a match letter. The samples are 32 µs apart, two per
line. The Q10 rows sample CRTC 1 status bit 5 instead. Line 0 is the VSYNC start
of row 30 in the frame where the trial begins. The letter compares the row with
the recorded values in
[crtc_probe_predictions.inc](crtc_probe_predictions.inc): `=` for both RTL
versions, `A` for master `8370864e`, `B` for the simplified line end in
`10490ea3`, `?` for neither. Rows marked `*` are controls on which both
versions agree.

| Question | Decides |
|---|---|
| Q1 | On the last line, whether C9=R9 still ends the row after R4 was changed and restored. |
| Q2 | Whether an R9 write on the last character of an ordinary row lets C4 step when R5 is not zero. |
| Q3 | Whether R5=C9+1 written after C0=2 ends the adjustment. |
| Q4 | Whether an R4 or R9 write late in the last line, with C9+1=R5, still changes the end of the frame. |
| Q5 | Up to which C0 a restored R4 wins over the end of the frame at C9=R9, C9+1=R5. |
| Q6 | What R8=3 does at C0=0 and C0=1 when C4=R4 and C9 is R9 or R9+1. |
| Q7 | Whether VSYNC survives R8=0 while the IVM delay is pending, and on which half-line. |
| Q8 | Whether an interlaced VSYNC is blocked by an R0=1 line just before its row, or by one on each side of the row start. |
| Q9 | Whether R5=0 ends the adjustment on a line with C4=R4 and C9=R9. |
| Q10 | Whether C4 advances on the extra interlace line. |
| Q11 | Whether R5=0 ends the adjustment on later rows. |
| Q12 | Whether an odd R9 and then R8=3 on a line with C4=R4 end the frame in both fields. |
| Q13 | Whether Last Line survives in IVM when R9 changes but its target does not, and R8=0 follows. |
| Q14 | Whether R9 written at C0=1 of the last IVM line ends the frame or starts an adjustment. |

The two versions differ in Q1 to Q4, Q6, Q8 and Q12 to Q14. They agree on Q5,
Q7 and Q9 to Q11, which check an inference that both share. On a CPC 664 both
are wrong in some rows of Q4 to Q7 and Q12 to Q14.

The C0 labels give the third microsecond of the `OUT`, as the ACCC does. The
R4 store in the RTL comes one character later
(`C0-R4-STORE` in [the evidence notes](../../docs/evidence/classic.md)).

Two benches replay the disk program on the production T80. They fail when the
number of rows or a value differs from the original machine. The match letter on
the screen always refers to the two recorded RTL versions.

- `make -C sim classic-crtc-probe-batch-test` runs the CRTC 0 pages, measured on a
  CPC 664.
- `make -C sim classic-crtc1-probe-test` runs the CRTC 1 page, measured on a CPC
  6128.

## Second counter and sync disk for the CPC 664 and 6128

Build with `python3 scripts/diagnostics/crtc_probe2.py OUTPUT_DIRECTORY`
and sjasmplus. Start `CRTC2.DSK` with `RUN"C"`. Photograph each page,
then tap Space. Type 0 gives five text pages and five pictures. Type 1
gives two text pages and seven pictures. Space cycles back to the results.
R on a text page repeats the measurements.

The builder imports the timing, parity lock, detection and text routines
from the first disk without changing its source. Each trial restores normal
timing before the next lock. Even the HSYNC test opens interrupts for a
fixed interval. It never waits for an interrupt. Technical information
sourced from the Amstrad CPC CRTC Compendium by Longshot (CC BY-NC-ND),
French v1.11, especially §§11.2, 11.6, 19.5 to 19.8 and 21.3.3.

Read the decimal trial number and settings, then hexadecimal mask, line
and number of changes across four passes. O and E select odd and even
frames. An asterisk marks a reference. Line 0 starts at row 30 VSYNC.
The line count samples once per 64 µs and stops at `0300` on timeout.
On 16-bit masks the first sample is bit 15. Most masks read VSYNC twice per line for
eight lines. H and M R6 read status bit 5. A 018 to 023 and N use one
bit. A zero mask in a count-only test has no meaning.

Both machines ran the disk on 22 December 2026. Their results, and what they
settle, are under C0-PROBE-2 and C1-PROBE-2 in the
[evidence page](../../docs/evidence/classic.md). The tables below were written
before that run: they say how to read a row and which alternatives it separates.
"Simulated" there means the RTL of that day.

`make -C sim classic-crtc-probe2-test` replays the disk against the measured
values. It boots the AMSDOS body directly on the production T80, in ranges
of up to 16 rows, with two passes. It selects each picture after detection in
place of keyboard input and reads the lines from the RGB output, in two
successive frames.

### CPC 664, CRTC 0

| Trials | How to read the result |
|---|---|
| A 000 to 017 | Late R8=3 on C9=R9. For R9=6, `0136` is the ordinary end and `0137` one more line. Extending the simulated cutoff to 15 gives `FFFC 0137` in 002, missing the measured `0000` mask. A pulse means row 39. Compare the two halves with ParityR6 held at 1 or changed to 0 by reaching R6=37. A parity-independent hold survives both. R9=5 and 7 bracket the even limit at C0=2 and 15. |
| A 018 to 023, V1 | On line 71, 018 to 020 read R7=0 and 021 to 023 write R7=38 then read. A 1 only in the first set indicates the origin, only in the second a retained 38. In V1 the shortest right bar means the address restarted. Look for a repeated first raster there. An extra raster on the old address that disappears when ParityR6 changes suggests an interlace line. A zero alone cannot rule out a delayed pin. |
| B 024 to 045 | Each field tests raw 6, then raw 7 with the first IVM burst (I), then raw 7 without it (R). Compare the no-final-write rows with C0=0, 1, 2. In 040, `0150` means wrap in adjustment and `0168` ordinary counting past the limit. If 038 also gives `0150`, the last write is unnecessary. If only 040 gives it, compare 044 to test the first burst. R keeps R9=8 until C0=18 of line 71. R9=6 on line 70 would step the row, so the two opening writes cannot be isolated completely. |
| C 046 to 049 | R7 marks the next row. A pulse moving to the opposite field on row 37 selects ParityC9. The same field on both rows selects ParityFrame. A simulation using frame parity alone gives `0000 0000 7FFF 7FFF` in mask order. |
| D 050 to 073 | R9 changes from 6 to 5 or 7 to 6 on the preceding line (P) or at C0=0, 1, 2, 12 of odd row 37. Exit at raw 2 or 3 respectively. A leading 1 means row 38 followed at once. Compare with P and STAY to locate when the row takes the low bit. A simulation with a live low bit gives `03FF` in 053 and 059 and `FFFF` in 065 and 071. |
| E 074 to 084 | Set or clear ISM on the last line. `FFFF 0139` means an extra line at 39, `0000 0138` no extra line. The simulated cutoff is 2. Moving it to 15 reverses both readings at 3 in simulation. |
| G 085 to 093 | At the end of four adjustment lines, an extra line at 39 gives `013D`, one at 40 lights 088 instead. If raising R5 on it prolongs adjustment, 087 moves later. Clearing R5 and restoring 12 on a row end either ends the frame at once (`0140`) or allows a pulse at 40. In the latter case R5 clears again before 12 and the counter wraps (`0160`). |
| F 094 to 127 | Clear R8 or write R7=33 on the first line. An immediate pin gives `FFFF`. A delayed pin rises at the midpoint in E or the next line in O. A fixed delay from the write would shift along with C0. Rows 124 to 127 repeat R7 on the extra line or in adjustment. Compare `07FF` for next-line onset with the ISM control `FFFF`. |
| Q 128 to 133 | R4 returns to 39 on adjustment raster 3. A pulse at 40 means the write was in time. Compare 61, 62, 63 and the next line with 29. |
| S 139 to 154 | Ordinary row 36. S writes R9 then R8 at 21 and 35, P puts R9 one line earlier, R reverses the writes. A pulse means row 37 arrived within eight lines. Differences between orders distinguish a retained comparison from the current R9 value. |
| V2 to V5 | V2 and V3 enter IVM on C0=0 of row 4 raster 2, then hold R9=6 in IVM from row 6. The first word lights only for RA=2. A lit word followed by the bar for 4 or 5 means the mode changed after that fetch. Look for 1,3,5,7 versus 0,2,4,6 in steady rows. V4 and V5 show adjustment on odd row 9 with R9=7. Row parity starts it on 0 in O and 1 in E, frame parity gives the reverse. |

F takes 16 reads seven µs apart. The IN strobe starts about 13 µs
after the write. Interleave 099 with 112 to 117 and 108 with 118 to
123 for one sample per µs at C0=12. The earliest interval between OUT
and IN is unobserved. V1 and V4 to V5 put the last row at 8 instead of 38
to bring it into view. The left bar marks RA modulo 8 by position, the
right bar grows by one byte per memory row. The caption occupies row 2.
A memory row is an address tag, so use the VSYNC tests for C4.

### CPC 6128, CRTC 1

| Trials | How to read the result |
|---|---|
| H 000 to 005, V6 and V7 | Status goes high on reaching 40. For R9=5 and R5=2 in IVM, `0000` means C4 held and `0C00` an extra step. Read the last raster before the origin directly on V6 and V7. Continuing gives 4 and 1, a restart gives 0. |
| J 006 to 008 | R4=39 on the first adjustment line with R5=12. Simulated C5 gives `0144` if free-running, `014C` if restarted on matching row 39. |
| J 009 to 014, 062 to 065 | R5=0 before a rematch. A later R5 value forces a second origin if C5 is still active. Keeping adjustment active in simulation gives `0141` for progressive and ISM, `013D` for IVM, `0145` for the C5=0 tests. |
| K 015 to 026 | R8=0 between row 33 entry and the midpoint. Zero means the pulse was lost. Leading zeros then ones mean a retained midpoint. All ones mean it was already high by the first read. On the last raster of row 32, R7=32 either starts the pulse (`FFFF`) or misses (`0000`). |
| L 027 to 029 | Widen R0 to 87 on an ordinary raster. `03FF 0139` includes the extra 24 µs. `3FFF 0138` ends the line as before. |
| M 030 to 053, V5 | OUTI writes around rollover. Compare the write at 63 with the earlier and, where present, later controls. R0 and R7 check timing. Early R4 gives `0130` versus `0138`. Early R9 gives `0137` versus a wrap. R5 from 4 to 1 gives `0139` versus `0159`. From 1 to 0 it cancels the end or leaves it in place. R6 gives `FFFF` versus `0000`. R8 tests where the first IVM stage catches line end. Simulating early storage for R4, R9, R6 and R8 gives `0130`, `0137`, mask `FFFF` and `FFFF 0137` respectively in 037, 040, 049 and 053. Deferred R8 in 053 gives `3FFF 0139`. Deferred R5 gives `0159` and `0139` in 043 and 046. On V5, missing the R1 address save repeats the right bar on the next row. |
| P 059 to 061 | Hold R0=0 for 32 µs at line start or across the 255 to 0 wrap. A paused width counter leaves VSYNC high in the window. Counting the short lines instead gave zero in both scratch runs. |
| V1 to V4 | Compare no arm, even arm, even arm then odd parity, and arm after the same switch. Reload returns the right bar to its shortest length on row 5. On row 6 a short bar still means address 3000, one byte longer means 3028. V3 following V2 means arm-time parity, following V4 means live parity. |

On both chips N (134 to 138 on type 0, 054 to 058 on type 1)
moves R2 past R0 for one sync. After 52 lines the low bit is 1 if
the interrupt arrived, 0 if a missing HSYNC delayed it. Compare the
held OUTI and immediate-port OUT with the earlier and later controls.
Disabling the early R2 write in simulation changes type 1 row 055 from 0 to 1.
For a held write the printed C0 is the outgoing character. A deferred
register first sees the value in the next character.

### Limits of the second disk

* The CPU cannot resolve the exact store edge, two writes in one
  character, the ordering of coincident rollover events, physical R2,
  R3, R6 and R7 apertures or fractional pulse widths. Snapshot latches
  have no original-machine counterpart. N covers two instruction forms
  with a held write. Other block outputs share the OUTI phase.
* CRTC 0 still needs separate work on R0=1 widening and the frozen or
  wrapped C0 cases, row-only display and parity, R6 skew, R7 with a
  repeated row at R4=R9=0 and the terminal R4/R9 interaction in IVM.
  These need different short-line or display controls. Q measures the
  ordinary rematch deadline. S omits duplicate ordering controls already
  covered by C, D and the earlier measured entry and exit tests.
* CRTC 1 still needs the R0-triggered RFD save, a coincident frame
  origin and arm, and R0=0 during interlaced VSYNC. L tests the duration
  of an ordinary widened line. P tests an active progressive pulse. The other cases need a different
  display test, a stuck frame or a second pulse calibration.
  The disk does not exercise other CRTC types or stock demo software.

## Third counter and sync disk for the CPC 664 and 6128

Build with `python3 scripts/diagnostics/crtc_probe3.py OUTPUT_DIRECTORY` and
sjasmplus. This is disk 3 D10. The binary must keep the hash in
`crtc_probe3.sha256`. Start `CRTC3.DSK` with `RUN"C"`, photograph the page, then tap
Space for each picture. R on the text page repeats the measurements. The captions
of the pictures still say D7 and D9.

The timing, the fields and the text routines are those of the first two disks. Each
row gives the hexadecimal mask, the line of the next VSYNC and D, which is 1 if the
second of the two passes differed from the first. Times are line and character from
the VSYNC of row 30. O and E select odd and even fields. A star marks a control.

Both machines ran it on 23 December 2026. The results are under C0-PROBE-3 and
C1-PROBE-3 in the [evidence page](../../docs/evidence/classic.md).

### Replay

`make -C sim classic-crtc-probe3-test` runs the disk as the machines did, all trials
in order and in two passes, then every picture. `PROBE3` selects less:

```sh
make -C sim classic-crtc-probe3-test PROBE3="1:V8 1:V10"      # two pictures
make -C sim classic-crtc-probe3-test PROBE3="--once 0:6-15"   # some trials, one pass
make -C sim classic-crtc-probe3-test PROBE3="--strict 0:38-45" # against the CPC only
make -C sim classic-crtc-probe3-quick                         # every trial and picture
```

The whole pages take about 21, 16, 30 and 30 minutes of processor time. Each is one
thread, so more cores do not help. The quick run takes about 45 minutes of processor
time in 33 jobs. On an idle core one picture takes 20 seconds, four trials 90 seconds
and trials 038 to 045 of CRTC 0, which run together, three minutes.

A range starts elsewhere in the frame than the whole run, which sets three limits:

- Trial 000 of CRTC 1 depends on the field it starts in. A longer range and the quick
  run execute it, print `NOT COMPARED` and count it at the end. `1:0` alone is
  refused. Only the whole pages compare it.
- On 032 to 036 of CRTC 1 the two photographs differ, and a range accepts either.
  Only `1:page` holds the RTL to `IMG_5197`. `1:rerun` and `1:rerun+1` hold it to
  `IMG_5208`, from the two fields that R can start 000 in. In the odd one, on
  `1:rerun`, 000 must give the value of `IMG_5197`.
- With `--once` a range has no second pass. D is neither printed nor compared.
  Whole pages always make both passes.

A picture fails if the guest does not reach its loop within a second of machine time,
or if VSYNC then stays at one level for 60 ms.

Without `--strict` a value passes if it is the measured one, or if it is the
recorded value of a known mismatch. A recorded value that is no longer needed
fails: delete it from `kKnownFirst6128` or `Page::rtl`.
With `--strict` only the measured values pass, so it fails until the RTL is right.
`--delay US` moves the start of the program within the frame, and `--press US` the
R key of `1:rerun` and `1:rerun+1`.

### CPC 664, CRTC 0

| Trials | What they do |
|---|---|
| 000, 001 | IVM on lines 68 to 70, then R8=3 at C0=1 of line 71 with C9=7. 000 repeats trial 040 of the second disk with R9=6. 001 holds R9=8 until C0=18 |
| 002, 003 | No earlier IVM. R9=5, C9=4, odd field, R8=3 at C0=1 or 2 |
| 004, 005 | Set R5=8, write R8=3 at C0=1 or 2 of line 70, then move R4 away. `0148` means the adjustment had yet to start |
| 006 to 013 | R8=3 at C0=12 of the last line, for R4=37 or 38, R9=7 or 6, both fields. One more line shows as a count one higher |
| 014, 015 | The same R4 with IVM held from row 33 to the end |
| 016 to 019 | R8 bit 0 set or cleared at C0=63 of the last line, or at C0=0 of the next (64) |
| 020 | R5=0 on the end of an adjustment line, R5=12, then R4=39 |
| 021 to 024 | R2=60 during a pulse of width 14, then R3=15 at the C0 shown. The low bit is 1 if the Gate Array counted a second HSYNC |
| 025 to 032, 037 | R7 made equal to the row just entered, then to the next. A mask with ones means that VSYNC came on the second match. 037 leaves IVM first |
| 033 to 036 | R3 changed by OUTI around the end of the 52nd HSYNC. The low bit is 1 if the interrupt came |
| 038 to 045 | IVM on odd row 35. R9 changes at C0=12 or 48 of the line where R8=0 comes at C0=30 |

### CPC 6128, CRTC 1

| Trials | What they do |
|---|---|
| 000, 001 | Trials 052 and 053 of the second disk, first in the run. 000 starts in either field, so its two passes can differ |
| 002, 003 | Trial 053 with the field selected |
| 004 to 015 | R6=35 on row 35 at the C0 shown. 16 reads of status bit 5, the first at C0=36 of the same line |
| 016, 017 | R8=1, even field. R7=33 at C0=40 of raster 2 of row 33, or R8=0 from C0=8 to 20 of raster 0 |
| 018 to 024 | R8=0 at the C0 shown of the line where C4 reaches R7 |
| 025 to 027 | No write. The reads move by 1 µs per trial, 7 µs apart |
| 028 to 031 | R0=0 or 1 for the time shown, during VSYNC |
| 032 to 036 | R0=87 by OUTI at C0=63, then one read of VSYNC at the C0 shown of the next line |

### Pictures

On V1 to V8 the bar on the left moves right by five bytes per raster. The bar on the
right is 4 bytes long, plus 2 for each memory row. The row at R12=32h has a bar apart.
The caption is memory row 2. V9 and V10 have one step per memory row.

| Page | What it does |
|---|---|
| V1, V2 | R6=12 on raster 1 of row 12, inside a white band, at C0=20 by OUT or OUTI |
| V3, V5 | R5=1 by OUTI at C0=63 of raster 0 of row 4, odd or even field |
| V4 | The same by OUT, on rows 3 and 6, odd field. On row 6 it is on raster 6 |
| V6, V7 | As V3 on row 5, odd field, or even field with R12=32h from line 113 to 122 |
| V8 | R1=20 during the last line of row 0, which misses the save. R12=32h on row 1, R5=1 on row 2, R12=32h again, R5=1 on raster 6 of row 5 |
| V9 | R5=1 by OUTI on the last character of a frame. Reference, odd arm and even arm, six rows each |
| V10 | Six bands. Reference. R1=70. R1=70 with IVM. Even arm at the end of row 1. The same in IVM. Even arm, then R1=70 across the end of row 1 and R12=32h for one row |

## Type 1 VSYNC disks for the CPC 6128

[crtc_probe4.asm](crtc_probe4.asm) and [crtc_probe5.asm](crtc_probe5.asm) are the machine
code of disks 4 and 5. Each binary must keep the hash in its `.sha256` file. On the disks a
BASIC program loads the code at &4000, calls it and prints the results from &7000. The
replay calls the measurement code directly. A CPC 6128 with CRTC 1 ran each disk twice
on 23 December 2026. The results are under C1-PROBE-4 and C1-PROBE-5 in the
[evidence page](../../docs/evidence/classic.md).

### Disk 4: matches during a pulse

| Rows | What they do |
|---|---|
| 00 to 09 | R0=R9=0, so each character is a row. R7 is 2 until a write on row 12. READS is VSYNC on rows 30 to 37, one bit each |
| 10 to 15 | R7=30. R8=0 is written on the row shown, near the start of the pulse |
| 16 to 19 | R7=34 on row 12, then R8=0 near the end of the pulse |
| 20 to 23 | R8=0 on row 12, then R7 made equal to the row just reached |
| 24 to 28 | R0=63. R7=32 at the C0 shown of the last line of an even pulse |

E and O are even and odd interlaced frames. MASK is 16 samples of VSYNC, 32 µs apart,
from C0=20 of line 75 (line 329 on rows 24 to 28).

### Disk 5: where a pulse rises and falls

Trials 00–16 shorten the line for 96 characters, with one line in each row. BITS is two groups of eight reads
of VSYNC, one character apart. The short-line trials sample near both edges. The page also
works out RISE, counted from C0=0 of the row that matches R7, and LENGTH.

| Rows | What they do |
|---|---|
| 00 to 08 | R0=0, 1, 2 and 3, even and odd. 02 is R0=0 in an even frame with R8=0 |
| 09 to 13 | R0=0 with a second R7 match 33, 34 or 35 rows after the first |
| 14 to 16 | R0=42 and 43. The pulse starts in the second group |
| 17, 18 | R0=63, an ordinary pulse |
| 19 | Rows 24 to 28 of disk 4 with R7=32 at C0=28 to 35. One read for each position |

### Replay

`make -C sim classic-crtc-probe4-test` replays all 29 rows of disk 4 in two passes, and
`classic-crtc-probe5-test` all 20 rows of disk 5. `PROBE4` and `PROBE5` select less:

```sh
make -C sim classic-crtc-probe4-test PROBE4="26"            # one row. 00 to 09 take longer
make -C sim classic-crtc-probe4-test PROBE4="whole"         # all rows in one run, one thread
```

A row passes only if it gives the measured values, with no change between passes.

## Sixth counter and sync disk for the CPC 664 and 6128

Build with `python3 scripts/diagnostics/crtc_probe6.py OUTPUT_DIRECTORY`.
Mount PROBE6.DSK and type `RUN"P6`. Photograph the full page including
CHECK. R repeats the run. Each row shows the first result A, the first
different result B if any, and a 16-bit history. A set bit marks a pass
different from A, starting at bit 15. OTHER counts results outside A and
B. SLIP counts losses of lock.

On the [664](../../docs/evidence/classic.md#c0-probe-6) the disk tests entry
into interlace video mode on the last row and changes to R3 as HSYNC ends.
On the [6128](../../docs/evidence/classic.md#c1-probe-6) it moves the R8
and R0 writes around the end of a line. LINE counts whole lines on
Type 0 and half lines on Type 1.

`make -C sim classic-crtc-probe6-test` checks both file digests and
replays one pass of each row on the production T80. It runs Type 1
row 00 twice, one frame apart. A row passes only with the measured values.
Use `PROBE6="1:06 1:07"` to run only rows 06 and 07.

## Seventh counter disk for the CPC 6128

Build with `python3 scripts/diagnostics/crtc_probe7.py OUTPUT_DIRECTORY`.
Mount PROBE7.DSK, type `RUN"P7` and photograph the page. The guest and the
page are those of the sixth disk ([crtc_row_probe.inc](crtc_row_probe.inc)),
with 8 passes and only CRTC 1 trials. The results are under
[C1-PROBE-7](../../docs/evidence/classic.md#c1-probe-7).

| Rows | What they do |
|---|---|
| 00 to 0B | R8=3 by OUTI on the raster C9 of an ordinary row, so that the line end is the first one counted in IVM, or on 04 the second. LINE shows whether the row ended there. O and E select odd and even fields |
| 0C | R0=87 by OUTI on the last character of a row |
| 0D, 0E | The same on the last character of the frame, with R5=0 and on the last of 4 adjustment lines |
| 0F, 10 | The same on the last row before 16 adjustment lines, and that frame without the write |

`make -C sim classic-crtc-probe7-test` checks both digests and replays every
row. `PROBE7` selects rows as `PROBE6` does.

## CPC 664 interlace parity and IVM entry

`make -C sim classic-parity-ivm-test` assembles Z8 from
[session_parity.asm](session_parity.asm), and Z9 and its tagged video
variant Z9V from [session_ivm.asm](session_ivm.asm), with sjasmplus.
[session_parity_ivm.py](session_parity_ivm.py) writes the shared font and
the Z9V row tags. All three binaries must match the programs extracted from
PACK.DSK. Each loads and starts at &4000. Z8 measures the frame period
before and after a row-only R6 change, including one reached through a
C4 wrap. Z9 samples VSYNC through the PPI after an R8 write that enters
interlace video mode at several C0 phases. Z9V shows which row each field
displays during that burst.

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
