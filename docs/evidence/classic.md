# Classic CPC evidence

See the [marker format and sources](README.md).

Test names below are `make -C sim` targets unless another directory is given.
Names such as `t35i_type0_r6_wrap_parity` are vectors inside `crtc-test`.
Codes such as `SHAKER 03AD` identify a test of the SHAKER suite by its page
number. `Z1` to `Z9`, `RFDTEST` and the like are probe programs.

"Peer" means another emulator used as a comparison. A result from an emulator
is never evidence of what the chip does.

## Machine identification

The CPC 664 (CRTC 0) and CPC 6128 (CRTC 1) used for the 21–27 December
2026 sessions are different units from those used through 19 December.
The 40010 marked 37AA was read on the earlier 664 on 12 December.
The two later machines' Gate Array markings are unconfirmed. Where a
replay uses the 40010 RTL, that identifies the simulation model.

## CRTC shared

### CRTC-CURSOR

- **Model limit.** At each character edge the outgoing AC raster
  opens the cursor window at R10 and closes it at R11. A tie opens
  it. AC is raw C9 on Type 0 and the displayed raster on Type 1.
  While the window and both display gates are open, compare live
  MA with R14/R15. Type 0 skew and byte masks affect DE alone.
  Neither chip models blink. French ACCC §22 p.250 describes the
  connector. It does not establish the window timing.
- **Checks.** `type0_display_cursor` and `type1_display_cursor`
  check the pulse and both neighbours at MA=3041h with different
  R6 writes. With R10=R11=1, both checks require a pulse on rasters
  1 and 2, ending when R11 moves to 3. PlayCity samples CURSOR on its
  CTC channel 1 input between CPU enables. An extra edge can trigger
  an NMI.
- **Open.** Trace CURSOR on the expansion connector alongside MA
  with equal R10 and R11, then distinct limits, including IVM.

### CRTC-SNA-LATCHES

- **Rule:** After a snapshot load, pending register writes start idle.
  The engines infer missing latches from the saved registers and counters
  where possible. SNA v3 has no address history, so both
  address pointers restart at R12/R13. The cursor window starts closed.
  Type 1 clears its live source, save inhibition and widening history.
  Row zero still selects R12/R13 independently. A missed save or active
  RFD can therefore give a different address after restore. Origin
  selects the live base but does not replace VMA'. With R1 held above
  R0 no save occurs, so a difference in VMA' can persist across frames.
- **Display:** Use C0<R1 and C4<R6 outside adjustment for the initial
  display gates. Both Type 0 skew taps start at their combined level.
  Type 1 takes previous equality from C4=R6 and clears status. The file
  cannot distinguish a missed R1, an earlier R6 hit followed by a rewrite,
  or an equality carried through origin. Compare after a complete frame.
- **Type 0 line end:** Last Line, armed adjustment, the comparisons with R5,
  C9=R9 of the character before and the R0=0 freeze are not in the file. On the
  clock after the load each takes its ordinary comparison from the restored
  counters and registers. At C0=2 rebuild the pair at C0=1. From C0=3
  infer an ordinary stop from the selected next raster and R5. A hit
  followed by a register change before the save cannot be reconstructed.
- **Type 0 in IVM:** A line restored with R8=3 is already doubled. V3 holds no
  field. With odd R9 a raster past C9=R9/2 belongs to a row whose ParityC9 is 0
  (ACCC §19.5.2 p.207 table). ParityFrame is then C4.0, and ParityR6 its inverse
  once C4 has reached R6. Every other raster fits both fields, and both parities
  restart even. Infer a deferred match only outside adjustment on that
  later raster. With R8 cleared, v3 cannot distinguish a doubled exit
  line from a progressive one. Restore a progressive line. A mid-line R9
  change can also erase the parity used at C0=0. Reconstruct that bit from
  the saved row and R9 with the inferred field (C0-IVM-PARITY-SEED).
- **Type 1 in IVM:** AC contains the displayed raster. Undo the odd-row
  inversion using the saved R9 to recover the base raster. The unknown
  frame parity starts even. Neither a legacy nor a v3 load is an R8
  transition. The added line has its own lifetime after adjustment,
  which the standard header cannot identify.
- **VSYNC pin:** Header B0 holds the logical pulse. In interlace the type 0 pin
  shows it later (C0-VSYNC-PIN-DELAY), so the pin, its delayed copies and the
  edge detector of the Gate Array restart from PPI port B, bit 0 of header 57h.
  A save between the two keeps the VSYNC interrupt in an even frame.
- **Sync edges at the save:** B2–B4 must account for every edge that B0 shows.
  The restored machine produces the others. On types 0–2 the saver reads the
  sync levels and counts after the pins settle. On types 3 and 4 the Gate
  Array counts a falling HSYNC [one character later](plus.md#asic-hsync-defer).
  The saver keeps B0 and waits for that count. While the fall is pending,
  either live B2=1 (VSYNC resynchronisation) or B3=51 (52nd line) could
  bring a future interrupt into B4. In either case `rtl/sna_save_capture.v`
  releases any CPU hold and retries at a later instruction boundary. This
  can skip a boundary even if B3 is below 32 or PRI masks the interrupt.
  The Gate Array alone decides whether to raise the request.
- **Open:** The state of these latches at the moment of saving is not in the
  file. A restored run can differ from an uninterrupted one:
  - With R8=1 or 3 and an unknown field, the restored run can start with the
    other field. The rows of IVM with odd R9 and the additional line then differ
    in number, so that frame ends up to two lines early or late and the fields
    can change places. They stay exchanged in the frames that follow.
  - The same unknown field affects a save in an odd IVM frame while the pin waits
    for the next line (C0-VSYNC-PIN-DELAY). The restart takes the half-line delay
    of an even frame. The VSYNC interrupt comes half a line early, or half a line
    late when the save comes after the midpoint. In that second case a VSYNC of
    one line is lost with its interrupt.
  - FIELD follows the reconstructed parity immediately. FRAME_FIELD starts
    low until the next true origin (CRTC-FIELD). Neither recovers a lost
    field phase.
  - With R6=0 the restored ParityR6 takes C4 as having reached R6, but the frame
    origin of an uninterrupted run does not. In IVM the parity then stays
    inverted.
  - On Type 0 a save on the additional interlace line, or on the single
    additional line of R0=1 with R5=0, restarts as an R5 line. If C9 has
    already reached R5, adjustment goes on for up to 32 lines.
  - Type 0 assumes that a saved C4=R7 has consumed the match. A row-only
    carry can leave it available. A transient unequal R7 after a blocked
    match can also hide that block from a save made while unequal.
  - Type 1 treats a match as used if logical VSYNC is high. If it
    is low and C0 has just reached the second half, a matching saved row
    can still start a pulse. A v3 file cannot show whether an earlier
    comparison already used that match. Nor can it record a comparison
    from the previous row when R0=0.
  - AF keeps elapsed whole lines even when VSYNC is low. Type 1 infers
    the missing half tick of an active pulse from C0 relative to the
    middle of the line, assuming a start at C0=0. A pulse that started in the
    middle of an even interlaced line ends half a line early or late. So can
    one whose R0 changed. Type 1 resumes counting on the next eligible
    edge. AF cannot distinguish a skipped first count from one still to
    come. Type 0 cannot recover a partial first line.
  - R4, R5 or R9 written after C0=1 of the saved line: the comparisons use the
    registers as saved, not the ones that decided at C0<2.
  - Older type 3 and 4 files can pair the CPU at the raw HSYNC fall with an
    interrupt due 1 µs later. V3 records neither the pending fall nor the
    time of assertion. The loader honours B4 immediately.
- **Replayed by:** `sna-round-trip-test`, `t22_type0_steady_ivm_snapshot`,
  `type0_line_end_snapshot`, `type1_legacy_odd_wrap`.
- **Integrated save, 2026-12-25.** In the production T80 `vsync-entry` test
  (`sim/sna_round_trip_test.cpp`), R2=55 and R3=8Eh put the two interrupting
  falls at VSYNC+69 and +3397 characters. Previously the IM 1 handler logged
  8246h instead of 8247h or 8F27h instead of 8F28h on reload. Saving at the
  next NOP preserves the uninterrupted guest log on both machines. The
  restored INT pin still leads by one master clock at apply, before either
  CPU samples it. The first acknowledge agrees at +96 clocks from the new
  save point.
  In a separate simulation, starting R2 at 54 or 55 and writing 55 during
  HSYNC gave byte-identical old files at C0=5 on each machine. The first
  acknowledge was due at +96 or +160 clocks respectively. Delaying B4 on
  load would break the first case.
- **Derived controls.** `type1_v3_active_half_line` saves at C0=31, 32, 33
  and 40 on the last line of a pulse with R0=63 and AF=15. It compares
  logical VSYNC and the pin with an uninterrupted run on every clock
  through expiry. Discarding the half tick delays the fall until MID.
  `type1_v3_before_middle` does the same for saves at 8, 31 and 32 of an even
  interlaced line, through the whole pulse. `type1_v3_unequal_row` saves
  during a pulse on a row that does not match R7. A later W7 must still
  start a pulse.
- **Restore comparison, 2026-12-23.** In the production T80 `vsync-match`
  profiles, the previous type 0 seed allowed a second match on a blocked
  or expired row and shifted the first interrupt by four or two lines.
  Restoring permission from C4≠R7 preserves the two uninterrupted traces
  and still admits a fresh match on a previously unequal row. On type 1,
  a save at C4/C9/C0=1/0/8 before even MID needs an open comparison while
  VSYNC is low. Losing that pulse moved the interrupt three lines earlier.
  The test compares the pin and interrupt each clock for 124 lines.
- **Limit of v3.** Two type 0 programs produced byte-identical saves at
  1/7/8 with R7=1 and width 1. Widening R0 from 1 to 63 at 0/7/1 carried
  C4 alone. Ordinary arrival had instead emitted a pulse. The same later
  R7 write started VSYNC only after the carry. Prefer the ordinary history.
  These are simulations. Q8 measures blocking on a running machine.

### CRTC-VSYNC-ACTIVE-MATCH

- **Model.** On Type 0 and in Type 1 direct mode, a row entry with
  C4=R7 during a pulse consumes the match. The pulse ends at its original
  deadline and a later write of the same R7 on that row cannot restart
  it. This extends the rule on repeated equality in the French ACCC
  §16.3 p.169. In an even interlaced frame Type 1 compares in the middle of
  the line and when R7 changes after it ([C1-MID-VSYNC-R8](#c1-mid-vsync-r8)).
  Either uses up the match in the same way. In both Type 1 modes we assume
  that rewriting the same R7 value does not trigger a comparison, even
  with an unused match. A comparison on the tick that ends the
  pulse extends it instead. [C1-PROBE-5](#c1-probe-5) trials 09–13
  constrain this case on Type 1 when R0=0.
- **Derived controls.** `type0_active_vsync_landing` and
  `type1_active_vsync_landing` start a 16-line pulse on row 1 with ten
  rasters per row. Set R7 to 2 or 3 while the pulse is high. Six lines
  into row 2, after expiry, write R7=2. Only the run with R7=3 at entry
  starts another pulse. `type1_mid_used_equality` writes a matching R7 after
  the middle of an even line during a pulse. The later middles of that row
  start nothing until R7 has differed.
- **Open.** Repeat this pair on each chip and sample PPI B.0 after
  the second write to distinguish the two histories.

### CRTC-FIELD

- **Rule.** FIELD is high for an even frame in IVM. FRAME_FIELD captures
  that level at the actual frame origin using incoming parity. It holds
  through R8 writes, parity settling and the additional line. R8=1 can
  shift VSYNC without selecting IVM (French ACCC §19.7.2 p.219).
- **MiSTer simulation, 2026-12-23.** With 312/313-line Full output, RA 0
  and 1 start paper at local rows 40 and 41. ASCAL uses the preceding
  field's last DE sample to select the plane. Even high places the two
  rows at 81 and 82. A compressed ruler replay through the nearest reader
  returned 0 through 7 in order. Reversing F1 gave gaps and the order
  0,2,1,4,3,6,5,7. This chooses the frame tag polarity. Using the same
  live polarity is an integration choice.
- **Regression.** `ascal-field-test` checks first-paper RA against the
  tag after entry from either progressive phase and exercises ASCAL headers.
  The Full geometry and ruler are separate experiments.
- **Open.** If Type 0 cannot reach R6 and repeats even frames, both
  outputs stay high in IVM. ASCAL leaves interlace after three unchanged
  VS rises. Host height can stay stale and the first low-field count can
  accumulate. Live FIELD also suppresses scandoubling. Repeated odd
  frames keep both outputs low. No special host policy is assumed.

### CRTC-R2-HELD-WRITE

- **Rule:** An R2 update by OUTI, in its fifth microsecond, that makes R2 equal
  to C0 acts as if R2 had been written before C0=R2. HSYNC starts 0.25 us
  sooner than with `OUT (C),r8` (ACCC §14.7.1 p.143). ACCC §14.9 p.146 draws
  it on the R2-NJIT timeline for CRTC 0, 1 and 2.
- **Measured:** Group N of C0-PROBE-2 and C1-PROBE-2, CRTC 0 and 1, R2 moved from 46 to
  70 on one line. The interrupt that counts 52 HSYNC is late, so the HSYNC is lost,
  with OUTI at C0=44 or 45 and with `OUT (n),A` at C0=45. It is on time with OUTI or
  `OUT (C),r8` at C0=46. A held write that moves R2 away from the incoming C0 thus
  cancels the pulse on both types.
- **Replayed by:** `classic-crtc-probe2-test`; `crtc2-mode-split-test`;
  `t09p_type1_held_r2_end_character`
  for the end-character test of ACCC §15.3.4 p.152.
- **Open:** The ACCC states the rule for OUTI only. It is applied to every
  write whose strobe starts before CLKEN: OUTI, OUTD, OTIR, OTDR and
  `OUT (n),A` share that phase (ACCC §4.4.4 Diagrams A p.30 and B p.31).
  `OUT (C),r` is held only with the no_wait speed option. The cancellation is
  inferred for CRTC 2. The exact acceptance window on the chip is not measured.

### CRTC-HS-WINDOW

Both chips compare stored R2 and R3 with C0 and C3. They sample once after
CLKEN and then every clock from +17. The first sample is +1 on Type 0 and
+5 on Type 1. These offsets are FPGA choices. The 40010 sees a new level
only on its next dot for colour, but its interrupt counter sees even a
one-clock fall. See C0-R3-JIT and C1-R3-JIT for the display evidence.

- **Held stores** update R2 or the entire R3 byte on CLKEN before the
  incoming comparison. The VSYNC counter on that edge sees the old R3.
  See CRTC-R2-HELD-WRITE and C1-R3-ZERO for the hardware observations.
  The model extends this ordering to a held change at the old width.
  Away from R2 the CPC 664 sees the new width. OUTI changes 11 to 15
  and 12 to 0 in C0-PROBE-3 trials 035 and 036, and 15 to 14 in
  C0-PROBE-6 row 0C. None ends the pulse at the old width. On C0=R2
  Type 0 is the exception, and the old width still ends the pulse
  (C0-R3-RESTART). On Type 1 this is an inference. With R0=7 and R2=6,
  OUTI 8 to 11 on the second visit continues the pulse to C3=11 without
  a fall or a second monitor pulse, as a case in `crtc-t80-test` checks.
  Probe that case and a held zero on a CPC with CRTC 1. Compare raw sync,
  monitor sync and the interrupt count to distinguish an extra fall
  from a monitor restart with the pin still high.
- **Late stores** take effect at the next sample. Fast captures at +25
  and +41 therefore take effect at +26 and +42. A +57 capture is held.
  See `crtc-cpu-phase-test` and the held turnover in `t33c`.
  Reopening R3 from zero or moving R2 onto the current C0 needs a live
  match. An R2 write during a pulse cannot queue another start, including
  when C0 stays at zero. The exact response in these cases is inferred.
- **Reset release** starts the sample age at zero. In `hsync_reset_release`,
  E is the first active CLKEN, with R0=63, R2=0 and R3=4. Type 0 released
  at E still samples the departing C0=0 and raises HSYNC as C0 advances
  to one. Type 1 released at E−4 still raises HSYNC at E. For Type 1
  released at E−3 through E, `0e3eb691` raised the pin at E+1 through E+4
  respectively. The new sample at E+5 sees C0=1, so the first pulse waits
  until the next line. This change follows from sampling the live match.
  The reset phases have not been measured on a CPC.
- **Restore** clears the sample age on a v3 load. The saved count and
  pin replace the tick. The next sample uses those values. Legacy
  formats load registers only.
  See `sna-round-trip-crtc-0` and `sna-round-trip-crtc-1`.

## CRTC type 0

### C0-PROBE-BATCH

- **Program:** `scripts/diagnostics/crtc_probe_batch.asm`, questions Q1 to Q8
  and Q12 to Q14. Each row prints 16 VSYNC samples, 32 µs apart, and the line of
  the next VSYNC.
- **Measured:** CPC 664, CRTC 0, 2026-12-22. All repeats of every row agree, and
  so does a second run. The entries of this chapter quote the rows they rest on.
- **Replayed by:** `classic-crtc-probe-batch-test`, which holds all 75 measured
  values.
- **Q6** tests entering IVM late in the row (C0-IVM-ODD-R9-ENTRY).
  Row 39, C9=6 in an odd frame with R8=3 at C0=12, gives `0000 0137`
  on both the machine and the RTL. Trial 002 of C0-PROBE-2 repeats it.
- **Row 50**, C9=7 in an even frame with R8=3 at C0=1, gives `0000 0150`.
  Trial 040 of C0-PROBE-2, trial 000 of C0-PROBE-3 and row 00 of C0-PROBE-6
  repeat it (C0-IVM-ODD-R9-ENTRY).
- **Source:** `IMG_5089.jpeg` (Q1 to Q5) and `IMG_5090.jpeg` (the rest) in
  `local/captures/crtc-probe-batch-20261222/`.

### C0-PROBE-2

- **Program:** `scripts/diagnostics/crtc_probe2.asm`, trials 000 to 154 in groups
  A to G, Q, N and S, and picture pages V1 to V5. The
  [row guide](../../scripts/diagnostics/README.md#second-counter-and-sync-disk-for-the-cpc-664-and-6128)
  describes each group. In the pages the left bar marks RA, the right bar marks the
  memory row, and the first word is lit only when the line starts with RA 2.
- **Measured:** The CPC 664 of C0-PROBE-BATCH, CRTC 0, 2026-12-22. All four passes of
  every row agree. Two photographs of each page show the same lines. The positions
  of the bars were fitted to a grid of lines: no bar is more than 0.2 line away.
- **Replayed by:** `classic-crtc-probe2-test`, which holds all 155 values and the
  lines of the five pages.
- **Measurement guide** for the counter and address rules.

  | Group | Rows | What the machine does | Entry |
  |---|---|---|---|
  | A | 000 to 004, 006, 020, 022, 023 | R8=3 at C0=2 to 15 of the last line, odd frame: one more line with R9=6, none with R9=5 or 7 | C0-IVM-ODD-R9-ENTRY |
  | B | 026, 040 | As A, and C9=7 on an even frame | C0-IVM-ODD-R9-ENTRY |
  | C | 047 | The next VSYNC comes 3 lines earlier | C0-IVM-ODD-R9-ENTRY |
  | D | 051 to 055, 057 to 060, 062 to 067, 069 to 072 | A new R9 parity on an odd row works the other way round | C0-IVM-ODD-R9-EXIT |
  | E | 076 to 078, 081 to 084 | R8 still adds or removes the additional line late in the last line | C0-ADD-LINE-DECISION |
  | G | 089 to 093 | R5=0 on an adjustment line that ends a row ends the frame | C0-LINE-END-COMPARE |
  | F | 126, 127 | R8=0 on the last adjustment line removes the additional line | C0-ADD-LINE-DECISION |
  | S | 142, 143, 145 | The next VSYNC comes one line earlier | C0-IVM-ODD-R9-ENTRY |
  | V1 | line 143 | The extra line of A has RA 7 and already shows the first memory row | C0-IVM-ODD-R9-ENTRY |
  | V2, V3 | line 106 | RA follows R8=3 within C0=0 | C0-IVM-MODE-LATCH |
  | V4 | from line 150 | No additional line in IVM with R9=7 and R4=8 | C0-ADD-LINE-DECISION |
- **Source:** `IMG_5163` to `IMG_5177` in
  `local/captures/crtc-probe-disk-2/664/`.

### C0-PROBE-3

- **Program:** `scripts/diagnostics/crtc_probe3.asm` (disk 3 D10), trials 000 to 045
  and picture pages V1 and V2. The
  [row guide](../../scripts/diagnostics/README.md#third-counter-and-sync-disk-for-the-cpc-664-and-6128)
  describes each trial. A row gives a mask, the line of the next VSYNC and D, which
  is 1 if the second pass differed from the first.
- **Measured:** CPC 664, CRTC 0, 2026-12-23, one run. D is 0 on every row. Trials
  004, 005 and 014 to 019 print no mask.
- **Replayed by:** `classic-crtc-probe3-test`, which holds all 46 rows and both
  pages.
- **Measured, R6 cut.** V1 writes R6=12 on raster 1 of row 12, at C0=20 by
  `OUT (C),r8`. V2 does it by OUTI. The white band stops on that line and does not
  come back below it. It stops at byte 42.0 on V1 and 44.0 on V2. On the CPC 6128 the
  same program stops it at 40.0 and 42.0 (C1-PROBE-3). So each machine cuts on a
  character boundary, the CRTC 0 one character later than the CRTC 1, and an OUTI one
  character later than an OUT (C0-R6-CHAR).
- **How the cut was read.** The dashes above the band start and end at known bytes.
  A smooth surface through their 138 to 140 ends gives the byte at any point of the
  photograph, with a scatter of under 0.1 byte. The step in the lower edge of the
  band is one line high. The four results are within 0.02 of a whole byte. The test
  allows half a byte, because the bright band can pull the picture sideways.
- **Source:** `IMG_5194` (rows), `IMG_5195` (V1) and `IMG_5196` (V2) in
  `local/captures/crtc-probe-disk-3/664/`.

### C0-PROBE-6

- **Measured** on a CPC 664 with CRTC 0, 24 December 2026. Two runs
  of [Disk 6](../../scripts/diagnostics/README.md#sixth-counter-and-sync-disk-for-the-cpc-664-and-6128)
  gave CHECK `AB92`. All 16 passes of each run agreed on all 14 rows.
  See `IMG_5272` and `IMG_5273` in `local/captures/cpc-m4-20261224/`.
- **Replayed by** `classic-crtc-probe6-test`. Each row must lock to
  VSYNC. Rows 00 to 06 show a VSYNC mask and rows 07 to 0D show
  the interrupt bit. LINE counts whole lines.
- **Rows 00 to 06** enter IVM at C0=1 or 2 of the last row. Row 00
  repeats Disk 2 trial 040 and D10 trial 000. R8=3 at C0=1 with R9=6
  and C9=7 gives `0000 0150`, at C0=2 `0000 0168`. Rows 02 to 06 do the
  same with odd R9, with and without an IVM line just before. None of
  them arms adjustment. See C0-IVM-ODD-R9-ENTRY.
- **Rows 07 to 0D** change R3 by OUTI around the end of a pulse. Rows 08
  and 09 do it as the old width expires on C0=R2, and give `0001 0138`:
  the interrupt counts one more HSYNC. Row 08 repeats D10 trial 022. Rows
  07, 0A and 0C each miss one of the conditions and count none. Rows 0B
  and 0D are controls. See C0-R3-RESTART. The page measures the
  interrupt, not the sub-character HSYNC edges.

### C0-R0-LATE-WRITE

- **Rule:** A late R0 update does not cancel a C0=R0 equality that was already
  sampled (ACCC §13.6.1 p.124).
- **Model:** The comparison is live. The board holds a write that starts in the
  second half of a character, such as an OUTI, until the clock after CLKEN
  (BOARD-CRTC-WRITE-PHASE). The line has ended by then. `OUT (C),r8` stores
  early in the character and takes effect at once.
- **Open:** The sampling instant on the chip is not measured.

### C0-R0-WIDENING

- **Rule:** Writing R0 from 1 to a larger value on C0=1 keeps the row increment
  of the line that was ending, even when the frame was not ending
  (ACCC §13.7.2 pp.126-128). Continued adjustment depends separately on the
  frame end having been armed (§13.7.2.2 p.128).
- **Replayed by:** `t35a_type0_r0_one_c0_1_widening_persists_adjustment`,
  `t35b_type0_r0_one_nonlast_widening_preserves_row_carry`.
- **Open:** The early OUT in ACCC §13.7.2.1 p.127 requires the row-only result
  for R5=R8=0. In `crtc-cpu-phase-test` a held launch at C0=0 enables
  at C0=1 and retains the carry. A held launch at C0=1 widens the single
  adjustment line that follows. A capture of both departures would test
  the inferred deadline.

### C0-LAST-LINE-R4

- **Rule:** The Last Line decision samples an R4 write in both opening
  characters, C0=0 and C0=1 (ACCC §12.2 pp.94-95).
- **Measured:** Stock SHAKER 03AD on CRTC 0. R4 made equal at C0=0, 1, 2 gives
  `110`. R4 made unequal at C0=0, 1, 2 gives `001`.
- **Replayed by:** `classic-r4-aperture-test`.
- **Source:** `CR_03AD_A.webp`.
- **Open:** Last Line can sample R4 data at CLKEN before the write is stored.
  The adjustment switch (§11.2.2 pp.82-83) sees the store at strobe release,
  which keeps the CPC 664 result of SHAKER 03FB (see
  [C0-R4-STORE](#c0-r4-store)). A break at C0=1 can therefore also set
  the switch at C0=2. Its overlap with an R9 write on the last character, and
  the physical write edge, are not measured.

### C0-R4-STORE

- **Rule:** On CRTC 0 an R4 write acts as if it is stored when its strobe ends.
- **Measured:** CPC 664, CRTC 0, SHAKER 03FB, 2026-11-29. The base photograph
  and the one that only delays the R4 write change their counts one character
  earlier than a model that stores R4 at the start of the strobe.
- **Replayed by:** `classic-r4-aperture-test`.
- **Source:** Run `shaker-c0-more-664-20261129`.
- **Open:** One store at strobe release is assumed. The Last Line comparison can
  also sample the byte before release (SHAKER 03AD, ACCC §12.2 pp.94-95). The
  adjustment comparison keeps its inclusive window (§11.2.2 pp.82-83).

### C0-ADJ-R4-REMATCH

- **Rule:** During adjustment, C4=R4 lets C9=R9 advance C4 and reset C9 again
  (ACCC §11.2.2 pp.82-83, §13.2.4 p.108). C0-LINE-END-COMPARE says which
  comparison wins when C9+1=R5 holds on the same line.
- **Measured:** CPC 664, CRTC 0, programs Z1 and Z1L, 2026-12-19. Restoring R4
  on the previous line or on the matching line gives VSYNC samples `111`.
  Restoring it after C9 has passed R9 leaves the exit at `100`. Trials 128 to 133
  of C0-PROBE-2: `OUT (C),r8` making R4 equal to C4 is in time up to C0=62 of the
  line with C9=R9 (`FFFF 0152`) and too late at C0=63 (`0000 014E`).
- **Replayed by:** `classic-r4-rematch-test`, `classic-crtc-probe2-test`.
- **Source:** `IMG_4551.HEIC` and `IMG_4552.HEIC` in
  `local/captures/hardware-session-2026-12-19/664/phone/`.

### C0-ADJ-R5-CANCEL

- **Rule:** R5 can enable adjustment through C0=2. After that, R5=0 cancels
  ordinary entry and a later positive value does not restore it
  (ACCC §13.2.1 p.106).
- **Measured:** CPC 664, CRTC 0, SHAKER E 03FA stock and programs Z3 and Z3S,
  2026-12-19. The poll counts are short even when R5 is restored nine
  characters later. Clearing R5 at C0=0 to 3 gives 4 polls, and at C0=61 to 63
  gives 1. Z3S adds 3 polls at C0=4, 5 and 16, 2 at C0=32 and 1 at C0=53.
- **Replayed by:** `classic-r4-aperture-test`.
- **Source:** `IMG_4565` (stock), `IMG_4569` (Z3) and `IMG_4577.jpg` (Z3S) in
  `local/captures/hardware-session-2026-12-19/664/phone/`.
- **Open:** Sampling once per character is inferred. If an R4 or R9 write has
  broken the last line, the calculated C9 decides instead (C0-LINE-END-COMPARE).

### C0-LINE-END-COMPARE

- **Rule:** C4=R4 and a raster match at either opening character arm
  adjustment. C9 normally clears on a raster match. During adjustment or
  once armed, clearing also requires C4=R4. Otherwise increment modulo 32
  (French ACCC §§10.3.1.2,11.2.2,12.2 pp.76–77,82–83,94–95).
- **MODEL LIMIT [C0-LINE-END-COMPARE]** At C0=2 compare zero with R5
  if both matches held at C0=1, otherwise compare C9+1. From C0=3 through
  line end compare the live next raster. Any hit while armed or adjusting
  seals completion. Later writes still affect the counters on an additional
  interlace line. G089–093 restore R4 while R5 is zero, selecting zero
  before R5 changes back. Q5 distinguishes restoring R4 at 1 from 2.
  A line ending at 1 has no such comparison. An intact pair with R5=0
  gets a single adjustment line (§13.2.5 p.109). A broken pair can instead
  enter adjustment and wait for the next wrap, as predicted in `t16m`.
- **Row step:** From C0=2, C4 can also use the preceding raster match,
  subject to the same selection by R4. A terminal R9 write can advance
  both C4 and C9 (§10.3.1.2 p.77).
- **Measured:** CPC 664, CRTC 0, probe batch (C0-PROBE-BATCH). Masks of `FFFF`
  or `FFFC` mean that C4 reached the row of VSYNC, and `0000` that it did not.
  - Q1, last line with R5=20: R4 broken at C0=35 and restored at C0=45 gives
    `FFFF 014C`, the same as no write. Not restored gives `0000 0144`. Writing
    the value that R9 already has at C0=63 changes nothing.
  - Q2, ordinary row, R9=10 at C0=63: C4 and C9 both step for R5=0
    (`FFFF 0133`) and for R5=4 (`FFFF 0137`).
  - Q3, R5=C9+1 on an additional line at C0=1, 2, 3, 30 and 62: `013C`, the
    adjustment ends there. One line late gives `015C`.
  - Q4, last line with C9+1=R5=8: R4=50 at C0=30, 61 and 62 ends the frame at
    once (`0000 0138`), at C0=63 it is too late (`FFFF 0140`, C0-R4-STORE).
    R9=12 at C0=62 and 63 also ends it at once. R9 stays 12 in the new frame
    until C9 has passed 7, so that row lasts 32 lines longer (`0000 0158`).
  - Q5, additional line with C9=21=R9 and R5=22: with R4 back by C0=1 the row
    steps (`FFFC 0164`), from C0=2 on the frame ends (`0000 014E`).
  - Q14, last line in IVM, R5=0, R9=3 at C0=1: C9 counts on to 31 at C4=38 and
    the frame ends at the wrap (`0000 0150`), in both fields.
  - Trials 089 to 093 of C0-PROBE-2, additional line that ends a row, R5=0 at C0=0, 1,
    2, 3 and 12, then R4=C4 at C0=27 and R5=12 at C0=45: the frame ends with that line
    (`0000 0140`).
- **Replayed by:** `classic-crtc-probe-batch-test`, `classic-crtc-probe2-test`,
  `e0_type0_ordinary_terminal_r9_row_step`,
  `type0_03fd_r9_write_spans_terminal_character`, `live_freeze_r5_rollover`,
  `type0_ivm_entry_on_last_line`, the `t16` vectors.
- **Source:** `IMG_5089.jpeg` and `IMG_5090.jpeg` (C0-PROBE-BATCH).
- **Open:** Trials 086 to 088 of C0-PROBE-2 with R9=7 give C4=39
  on the added line and a later R5=12 cannot prolong it. In `t16n2`,
  restoring R4=39 and matching R9=3 predicts a further step to C4=40.
  A row marker on that rematch would discriminate the two cases.

### C0-R9-TERMINAL-R4

- **Rule:** An unequal R4 selects the C9/R5 comparison (ACCC §11.2.2 p.83). An
  R9 write on the last character then holds C4 while R4 is unequal, and lets it
  advance when R4 has been restored. The break is not remembered.
- **Measured:** CPC 664, CRTC 0, SHAKER E 03FC, stock and program Z4,
  2026-12-19. Z4 breaks R4 and restores it before the R9 write. All 12 words
  agree between the two; rows 9 and 12 read `0001` and `081D`. Row 9 at `0015`
  would mean that the break is remembered.
- **Replayed by:** `classic-r4-aperture-test` (the caller's writes and poll loop
  of both programs on the production T80, all 12 words each),
  `type0_03fc_terminal_r9_after_r4_break` (C4, C9 and VSYNC at the pins).
- **Source:** `IMG_4567.HEIC` (stock) and `IMG_4571.HEIC` (Z4) in
  `local/captures/hardware-session-2026-12-19/664/phone/`.
- **Open:** An R4 write at the same line end, and the interaction with IVM, are
  not measured.

### C0-IVM-MODE-LATCH

- **Rule:** The mode of a line follows R8 while C0=0 and then holds until the
  next C0=0 (ACCC §13.2.1 p.106, §19.8.1 p.220). In IVM the line compares
  C9.VMA with the limit and uses it as its address. The limit itself follows R8
  at once (C0-IVM-ODD-R9-ENTRY). While R0=0 holds C0 at 0, the mode keeps
  following R8.
- **Measured:** CPC 664, CRTC 0, probe batch Q6 (C0-PROBE-BATCH), R8=3 on a line
  with C4=R4. With C9=6=R9, C0=0 in either field gives the same result as C0=63
  of the line before (`0000 0168`): C9.VMA no longer matches and C9 runs on. With
  C9=7=R9+1 in an odd frame, C0=0 gives `0000 0168` and C0=1 gives `FFFC 0138`:
  at C0=1 the line still compares C9.
- **Measured, RA:** Pages V2 and V3 of C0-PROBE-2 write R8=3 at C0=0 of raster 2,
  outside a last line. The first word of that line is dark on all four photographs,
  so RA is no longer 2 when the Gate Array reads the two bytes of C0=0. The bars from
  C0=3 on show RA 5 in an odd frame and RA 4 in an even one.
- **Replayed by:** `classic-crtc-probe-batch-test`, `classic-crtc-probe2-test`, the
  `t22` vectors for the
  worked tables of pp.221-225, `b1_type0_r8_at_next_raster`,
  `type0_live_first_word`, `b1_type0_ivm_first_address_context`,
  `b1_type0_ivm_real_rollover_before_freeze`, and `t22_type0_steady_ivm_snapshot`
  for a line restored from a snapshot.
- **Source:** `IMG_5090.jpeg` (C0-PROBE-BATCH).
- **Open:** The measurement covers the counters, with writes at C0=63, 0 and 1. The
  exact switching instant inside C0=0 is a model. C0 wrapping from 255 to 0 latches the
  mode like a line start, also inferred.

### C0-IVM-ODD-R9-ENTRY

- **Rule:** In IVM replace the low bit of the limit with ParityC9.
  Compare against the address of the current line, which can still be
  raw C9 on entry (French ACCC §§19.5.2,19.8.1 pp.206–208,220–223).
- **MODEL LIMIT [C0-IVM-ODD-R9-ENTRY]** With odd R9 and even ParityC9,
  a match at line end defers the row step for one raster. Changing R9
  after missing the lower address cannot create that deferred match.
- **Arming:** With even R9, C9=R9+1 and C4=R4 in an even frame, R8=3
  landing on C0=1 arms adjustment but does not reset C9. With R5=0 the
  frame then ends when C9 wraps. The ACCC does not describe this case. On the
  line of the R8 write p.220 compares C9 with `R9 or ParitéFrame`, here 7 with 6.
- **MODEL LIMIT [C0-IVM-ODD-R9-ENTRY]** In IVM the arming test ignores
  bit 0 of an even R9. The C9 reset and the R5 test keep the full
  comparison. On a line that starts in IVM both sides carry the same
  parity, so only an entry at C0=1 can show the difference. No state is needed.
- **Measured:** CPC 664, CRTC 0.
  - Programs Z9 and Z9V, 2026-12-19: R9=5 at C0=0 to 3, followed by R8=3, gives
    `0001/7F80` across the fields, with one hold at row 6 and one advance.
  - Probe batch Q12 (C0-PROBE-BATCH), last line with R9=5 at C0=1 and R8=3 at
    C0=15. With C9=5 the frame ends in both fields (`0000 0134`): Last Line is
    settled by then. With C9=4 the frame ends on the next line in an even frame
    (`0000 0134`), after a deferred match at 4. In an odd frame C9
    runs on (`0000 0178`).
  - Trials 046 to 049 of C0-PROBE-2 write R9=5 and R8=3 on raster 4 of row 36 or 37
    and mark the next row with VSYNC. It is seen after row 36 in the even frame
    (`7FFF`) and after row 37 in the odd one (`FFFF`), and not in the two other cases
    (`0000`). ParityFrame alone cannot give this, ParityC9 does.
  - The stock SHAKER B1 test with R9E57 covers the later write at C0=21.
  - Arming, C9=7 with R9=6 in an even frame, after IVM on lines 68 to 70: R8=3 at
    C0=1 gives `0000 0150` on four disks (row 50 of C0-PROBE-BATCH, trial 040 of
    C0-PROBE-2, trial 000 of C0-PROBE-3, row 00 of C0-PROBE-6). Without that write
    (038 of C0-PROBE-2), or with it at C0=0 or 2 (039, 041), the result is `0000 0168`.
    So it is in 001 of C0-PROBE-3, which holds R9=8 until C0=18.
  - Odd R9 does not arm there. R9=5 with C9=4 in an odd frame gives `0000 0168` and
    R9=7 with C9=6 in an even one `0000 0148`, also just after an IVM line (rows 02 to
    06 of C0-PROBE-6). So an IVM line before the write is not the cause on its own.
- **Replayed by:** `classic-crtc-probe6-test`, `classic-crtc-probe3-test`, `classic-parity-ivm-test`,
  `classic-crtc-probe-batch-test`, `classic-crtc-probe2-test`,
  `t29d_type0_odd_r9_switch_line`, the `b1_type0` entry vectors.
- **Source:** `IMG_4558.HEIC` and `IMG_4574.MOV` in
  `local/captures/hardware-session-2026-12-19/664/phone/`, `IMG_5090.jpeg`
  (C0-PROBE-BATCH), C0-PROBE-2, C0-PROBE-3 and C0-PROBE-6.
- **Open:**
  - The program shows where rows and frames end. The comparisons that lead there
    are a model.
  - With even R9, late entry in an odd frame tests the extra line
    (row 39 of C0-PROBE-BATCH, trials 000 to 023 and 026 of C0-PROBE-2).
    R8=3 on the last line C9=R9=6, at C0=2,
    3, 12 or 15, gives one more line. It does not come when R6 was reached on row 37
    (008 to 011), which points to ParityR6. Nor does it with R9=5 or 7 at C0=2 or 15.
    C4 is still 38 on that line (022, 023). On page V1, with the last row at 8, it
    shows RA 7 and already the first memory row of the next frame (line 143).
  - Every arming case with even R9 also follows an IVM line. A rule that needs
    both fits too. Without that line, R9 would have to become 6 between the row test
    of the line before and C0=1, just ahead of the R8 write. No program that does it
    is known.

### C0-IVM-PARITY-SEED

- **Rule:** ParityC9 is ParityFrame, inverted on odd C4 when R9 is odd (ACCC
  §19.5.2 pp.206-208). With even R9 all rows of a frame have the same parity, and
  the next frame shows the other rasters (§19.3.2.2 p.201). Each line forms
  ParityC9 again and keeps it to its end. The chip forms C9.VMA with that parity
  when C0 returns to 0 (§19.8.1 pp.220-221). Trials 047, 142, 143 and 145 of
  C0-PROBE-2 exercise entry following an R9 change in the same row.
- **Measured bounds** of the sample, CPC 664, writes to R9 that change its parity
  on odd rows:
  - It is taken on every line, not once per row. Trials 050 to 073 of C0-PROBE-2
    write R9 at C0=0, 1, 2 or 12 of the first line of row 37, and the later lines
    follow the new parity.
  - It is taken before C0=12. In disk 3 trials 038, 040, 042 and 044 (D10,
    C0-IVM-ODD-R9-EXIT) W9 at C0=12 leaves the parity of its own line alone, as W9
    at C0=48 does in 039, 041, 043 and 045.
- **MODEL LIMIT [C0-IVM-PARITY-SEED]** Sample with the line mode, on the last
  clock of C0=0 (C0-IVM-MODE-LATCH). The same sample gives the address and the
  low bit of the limit. If R9 changes parity on an odd row and R8=3 follows on
  the same line, the limit keeps the parity from C0=0. A limit that takes the new
  one fits all measured rows too.
- **Measured:** C0-PROBE-2. In steady IVM with R9=6 every row shows RA 1, 3, 5, 7
  in an odd frame (V2) and 0, 2, 4, 6 in an even one (V3). With R9=7 the ten R5
  lines after row 8 show RA 0, 2, 4, 6, 0 / 2, 4, 6, 0, 2 in an odd frame (V4) and
  1, 3, 5, 7 / 1, 3, 5, 7 / 1, 3 in an even one (V5). Neither page has an additional
  line.
- **Replayed by:** `classic-crtc-probe3-test`, `classic-crtc-probe2-test`.
  `t29f_type0_odd_r9_ivm_entry_on_odd_row`, from SHAKER 02DD.
  `t29a`, `t29b` and `t29g_type0_even_r9_fields_alternate` check the rasters of
  both fields against the ACCC. `type0_exit_write_order` checks W9 at C0=12 and 48.
  `t22_type0_steady_ivm_snapshot` checks lines restored from a snapshot, which
  form the parity from the saved C4 and R9.
- **Open:** The rasters of vertical adjustment are measured with R9=7 only.
  W9 at C0=1 to 11 of the line it would change is not measured, nor is C0=0. Repeat
  038 and 042 with W9 at C0=0, 1, 2 and 6 to find the sample. Repeat them with
  R8=0 before the line, W9 at C0=12 and R8=3 at C0=30, to separate the limit from
  the address.

### C0-IVM-ODD-R9-EXIT

- **Rule:** After C0=0, leaving IVM keeps the doubled address until the
  next line but immediately restores the plain R9 limit. French ACCC
  §19.8.1 p.221 gives R9=6, C9=3 in an odd frame. C9.VMA=7 still
  compares equal when R9 becomes 7 after exit, so the next row starts.
  The address bit is the ParityC9 of the line, so an R9 write on the exit
  line changes only the limit, before or after R8=0 (C0-IVM-PARITY-SEED).
- **MODEL LIMIT [C0-IVM-ODD-R9-EXIT]** An already deferred match survives
  exit (C0-IVM-ODD-R9-ENTRY). In D062 changing R9 to 5 at RA=6 cannot
  substitute for an earlier match at RA=4.
- **Measured:** CPC 664, CRTC 0. Q7 and Q13 of C0-PROBE-BATCH are in even frames.
  - Q7, R9=7: R8=0 at C0=30 of a line with C9.VMA=8 ends the row, so the limit
    appears to be R9+1 (`FFFE 025B`).
  - Q13, last line with R5=3, C9.VMA=6 and R9=6: R8=0 alone ends the row
    (`FFFC 0136`). With R9=5 at C0=12 before it, C9 counts on for two more lines
    (`3FFF 0139`).
  - Trials 050 to 073 of C0-PROBE-2 lower R9 from 6 to 5 or from 7 to 6 around odd
    row 37 and write R8=0 on raster 2 or 3 of that row. A mask of `FFFF` means that
    row 38 had started by the first sample. With the R9 write at C0=0, 1, 2 or 12 of
    the first line of row 37, the odd frame gives `03FF` and the even frame `FFFF`,
    for both pairs of R9. The preceding-line writes 050, 056, 062, 068
    and the continued IVM controls 055, 061, 067, 073 are separate cases.
  - Disk 3 trials 038 to 045 (D10), 2026-12-23. On raster 3 of odd row 35, R8=0
    comes at C0=30 and R9 changes parity at C0=12 or 48. A mask of `FFFF` means
    that row 36 follows at once. Both write times agree in every pair, so
    neither the exit nor C0=R1 samples R9. The masks of 010 (odd, `0000`) and
    012 (even, `FFFC`) confirm the field lock.

    | Trials | Frame | R9 | C9.VMA | CPC 664 |
    |---|---|---|---|---|
    | 038, 039 | odd | 6 to 7 | 7 | `FFFF 0134` |
    | 040, 041 | even | 6 to 7 | 6 | `00FF 0138` |
    | 042, 043 | odd | 7 to 6 | 6 | `FFFF 0133` |
    | 044, 045 | even | 7 to 6 | 7 | `03FF 0136` |
- **Replayed by:** `classic-crtc-probe3-test`, `classic-crtc-probe-batch-test`, `classic-crtc-probe2-test`,
  `t30a`, `t30b`, `type0_exit_write_order` and `type0_b1_odd_r9_ivm_exit`.
  The last follows SHAKER 0138 and 013A with the 03ED calibration.
  `type0_exit_write_order` holds the eight cases of D10 038 to 045 at the pins.
- **Source:** `IMG_5090.jpeg` (C0-PROBE-BATCH), and `IMG_5194.DNG` in
  `local/captures/crtc-probe-disk-3/664/` (D10).
- **Open:** The program shows where row 36 starts, not the address pins. The
  even row and the late R9 rewrite in the SHAKER pin test are predictions.
  Raising R9 to 7 at RA=4 and restoring 5 at RA=6 misses the earlier match.
  Repeat that rewrite on a 664 alongside the original 0138/013A programs.

### C0-ADD-LINE-DECISION

- **Rule:** With R8 bit 0 set and odd ParityR6 a line follows the end of the
  frame (ACCC §19.6.1 p.217). In IVM with odd R9 the CPC 664 adds it only
  when R4 is odd, in both fields. The ACCC does not mention this case. Rows of
  IVM with odd R9 differ by one line in turn (§19.5.2 pp.206-207). An odd number
  of rows, R4+1, therefore already gives an even and an odd frame lengths
  one line apart, which is what the additional line does for the other settings.
  That is the likely reason, not a measurement.
- **MODEL LIMIT [C0-ADD-LINE-DECISION]** Sample R8 bit 0, ParityR6, R9 bit 0 and
  R4 bit 0 at completion. Read R4 from the register, with the value that the row
  comparison uses. Start the new address on this line, retain the ordinary
  row and raster decisions and take origin at its end.
- **Measured:** CPC 664, CRTC 0, disk 3 (D10), 2026-12-23, R5=0, ParityR6 odd.

  | Trials | Frame | R9 | R4 | CPC 664 | Additional line |
  |---|---|---|---|---|---|
  | 006 | odd | 7 | 37 | `0000 0131` | yes |
  | 007 | odd | 7 | 38 | `0000 0138` | no |
  | 008 | even | 7 | 37 | `FFFC 0131` | yes |
  | 009 | even | 7 | 38 | `0000 0138` | no |
  | 010, 011 | odd | 6 | 37, 38 | `0000 012E`, `0000 0137` | yes |
  | 012, 013 | even | 6 | 37, 38 | `FFFC 012E`, `FFFC 0137` | yes |
  | 014, 015 | even, IVM held | 7 | 37, 38 | `012D`, `0131` | yes, no |

- **Measured:** CPC 664, CRTC 0, probe batch (C0-PROBE-BATCH), odd frame with
  R5=0. R8=3 at C0=1 adds the line, and C4 reaches 39 on it (Q6, C9=7,
  `FFFC 0138`). With R9=5 and R4=38, R8=3 at C0=15 does not (Q12, C9=5,
  `0000 0134`).
- **Measured:** C0-PROBE-2, odd frame.
  - Trials 074 to 084 keep the frame out of IVM. R8=1 written at C0=1, 2, 3, 8 or 15
    of the last line adds the line (`FFFF 0139`). R8=0 written at C0=1, 2, 3, 8, 15
    or 50 removes it (`0000 0138`).
  - 126 and 127 clear R8 on the last adjustment line. The line does not come (`013C`).
  - R8=3 on the last line with R9=5 or 7 adds no line even at C0=2 (004, 006), where
    R8=1 at C0=1 with R9=6 does (017). R4 is 38 there. In page V4, in IVM with R9=7,
    the ten R5 lines lead straight to the frame origin. R4 is 8 and C4 is 9 by then,
    so the rule does not read the parity of C4 at completion. V5 says nothing here,
    since its ParityR6 is even.
- **Replayed by:** `classic-crtc-probe3-test`, `classic-crtc-probe-batch-test`, `classic-crtc-probe2-test`.
  `t29b` checks even, odd and frozen odd frames with R4=2 and 3, and `t29c` the
  VSYNC of the odd frame after both.
- **Source:** `IMG_5090.jpeg` (C0-PROBE-BATCH), C0-PROBE-2, and `IMG_5194.DNG` in
  `local/captures/crtc-probe-disk-3/664/` (D10).
- **Open:** Later writes than the observed bounds remain unmeasured.
  Live R4 is a choice. The parity of the row where C4 matched R4 gives the same
  measured results. To separate them, change the parity of R4 during adjustment in
  IVM with R9=7. R9 changed after the last-line match is not measured either.
  Only R4=8, 37 and 38 are measured with odd R9.

### C0-R6-PARITY-ROW

- **Rule:** C4 reaching R6 updates the parity for the next frame
  (ACCC §19.5.2 p.206). This also holds when C4 advances through an R0
  widening.
- **Measured:** CPC 664, CRTC 0, program Z8 WRAP, 2026-12-19. The period changes
  from 313 to 312 lines, two of each.
- **Replayed by:** `t35i_type0_r6_wrap_parity`, `classic-parity-ivm-test`.
- **Source:** `IMG_4557.HEIC` in
  `local/captures/hardware-session-2026-12-19/664/phone/`.
- **Open:** The match is applied to every write of C4. Z8 covers only the carry
  caused by the widening.

### C0-R6-CHAR

- **Rule:** A write to R6 changes paper from the character after the write. This
  holds for the close at C4=R6 and for the start and end of the R6=0 mask.
- **Measured:** CPC 664, CRTC 0, pages V1 and V2 of C0-PROBE-3 (D10), 2026-12-23.
  OUT at C0=20 stops the ink at byte 42.0, OUTI at C0=20 at byte 44.0.
- **Measured:** Logon System's SHAKER 2.7 photographs of an original CPC with
  CRTC 0. Bytes count from the left edge of paper. The writes are all `OUT (C),r8`.

  | Page | First write | Photograph |
  |---|---|---|
  | 009D | R6=0, C4=C9=0, C0=9 | gaps from 20.2, 22.2, 24.2, 26.2, 36.1 and 38.1, each one byte |
  | 009F | R6=0, C4=C9=0, C0=7 | gap centres 16.5, 18.7, 20.3, 22.5 |
  | 009E, 00A4 | R6=0, C4=0 C9=1, C0=9 | stops at 20.1 and 20.2 |
  | 00A5 | R6=C4=9, C0=4 | stops at 10.2 |
  | 00AE | R6=C4=37 in adjustment, C0=4 | stops at 10.0 |
  | 00AC | R6=0, C4=38, C0=4 | no change |

- **How they were read.** The caption glyphs give the scale along the line, and the
  field width at the raster corrects it. The error is taken as half a byte.
- **Bounds.** A close leaves the odd byte fetched as C0 advances and removes the
  even byte fetched 44 clocks later. The change reaches the Gate Array between the
  two. The R6=0 mask touches even bytes only, so its bounds are one character apart.
- **MODEL LIMIT [C0-R6-CHAR]** R6 is sampled when C0 advances, against the character
  that ends and the one that begins. The outgoing comparison keeps a match written on
  the last character of a row. The internal clock is not measured, nor the effect on
  CURSOR. A nonzero skew delays the result by its one or two characters.
- **Replayed by:** `classic-crtc-probe3-test` (V1, V2) and `classic-r3-position-test`,
  which makes the writes of each SHAKER page at the same C4, C9 and C0.
- **Source:** `IMG_5195`, `IMG_5196` and the `AP_CRTC0_B`, `C`, `D`, `E`, `F`, `I` and
  `K` photographs under `images/cpc/CPC/` on the SHAKER site.

### C0-R6-ROW-DISPLAY

- **Rule:** A true frame origin opens vertical display. A match of C4
  and R6 closes it even on a row-only carry. At C4=C9=0 only C0=R1
  makes the match definitive (French ACCC §§18.1,18.2.2,18.3.2
  pp.189,191). A row-only return to 0/0 cannot reopen display.
- **Replayed by:** `t35c_type0_r0_one_midline_row_keeps_r6_border`,
  `t35e_type0_frozen_row_keeps_r6_border`,
  `t35g_type0_last_row_keeps_r6_border`, `type0_display_cursor`,
  `type1_display_cursor` and `crtc-t80-test`. On row 1 a matching
  OUTI still closes both chips after a second OUTI restores R6.
- **Open:** Z8 measures parity only. Check DE on a carry to 0/0 and
  CURSOR after a matching R6 write on both chips. The model suppresses
  CURSOR after the match. Type 0 qualifies it before byte masks and
  skew (§22 p.250). Type 1 also suppresses it during the temporary
  R6=0 mask. Both pin behaviours need measurement.
  A write during the cursor character leaves that pulse whole on Type 0.
  On Type 1 it cuts the pulse to 9 clocks for an OUT and 1 for an OUTI,
  which the CTC can miss between two of its clock enables.
  PlayCity connects this pin to CTC channel 1. In a simulation on
  2026-12-23, setting R6=1 at 1/1/20 suppressed the entire 64-clock
  pulse at MA=3041h, C0=25. Setting R6=2 preserved it. With control
  57h and time constant 1 the CTC gave zero and one NMI respectively
  at all 16 phases of the clock enable. This is a consumer check only.

### C0-R6-FROZEN-BORDER

- **Rule:** At frozen C0=C4=C9=0, thawing with R6 still zero resumes
  first-line alternation (French §18.3.2 p.191). Restoring R6 to a
  positive value before thaw holds border until true origin. The
  restore is sampled at CLKEN like any other R6 change (C0-R6-CHAR), so
  the odd byte of the character that receives it still shows paper.
- **Replayed by:** `type0_frozen_origin_r6_restore_order`, from SHAKER BU 021B.
- **Open:** BU constrains the restore order. The same rule applies if
  R6 was already zero before freeze. In the 2026-12-23 pin replay,
  start with R6=0 and freeze on the first raster at C0=0. Use 88-clock
  writes from +9, four characters apart. At `28b52af9` and `5e2e8d98`,
  thawing before R6=25 gives two paper bytes. With R6 restored first
  the former gives paper and the latter border. Compare both histories
  on a 664.

### C0-R6-WRITE-APERTURE

- **Rule:** On the first raster a match closes display only at C0=R1.
  R6 is compared as C0 advances (C0-R6-CHAR), so a write during C0=R1
  still counts. A held write waits for ENABLE.
- **Replayed by:** `crtc-cpu-phase-test` checks BU at the GA DAC.
  `type0_r6_deadline` checks R6=0 at C0=39,40,41 for R1=40, moving
  R1 onto C0 and a zero R1 at origin. `type0_static_r6_r1_40`,
  `type0_static_r6_r1_64`, `type0_static_r6_r1_70` and
  `type0_r6_cancel_r1_64` distinguish the first raster from later ones.
  In `type0_r6_no_r1_hit` restoring at 62 cancels, restoring at 1
  on the next raster is too late.
- **Open:** Photograph the three writes around R1 on a 664, restoring
  R6 four characters later. The next raster should be blank for 39
  and 40, visible for 41. The close at exactly 40 is inferred. With
  R1=R6=0 at origin the model closes the entire frame, even if both
  registers subsequently become positive. Test this separately and
  probe the frozen byte at the fetch edge.

### C0-R6-ZERO-BYTES

- **Rule:** With R6=0 and no skew on the first raster, each displayed
  character shows border on its even byte and picture on its odd byte.
  See [C0-R6-SKEW](#c0-r6-skew) for the effect of R8.
- **Measured:** Published SHAKER photographs of an original CPC with CRTC 0.
  AP 009C shows 40 dashes of eight dots across R1=40, with a pitch of 16.
  B7 01BC shows border on the even byte above `C`, display on the odd byte
  above `R`, and border on C0=63 left of `C`. AP 009D and 009F show notches on
  even bytes for R6=0 and R6=8 written mid-line. C0-R6-CHAR gives their positions.
- **Replayed by:** `t34a_type0_r6_zero_first_line_cancellation`,
  `classic-r3-position-test`.
- **Source:** `AP_CRTC0_A2.webp`, `B7_CRTC0_I.webp`, `AP_CRTC0_B.webp` and
  `AP_CRTC0_D.webp` under `images/cpc/CPC/` on the SHAKER site.
- **Open:** ACCC §18.3.2 p.191 gives opposite orders in its DE sentence and in
  its BORDER bullets. The photographs agree with the bullets. The first-half DE
  mask is inferred. The phase of the HD6845S DE pin against CCLK remains open.

### C0-R6-SKEW

- **HARDWARE VERIFIED [C0-R6-SKEW]** On Type 0 with C4=C9=R6=0, R8
  selects alternating picture and border bytes (`#00`), full picture
  (`#10` or `#20`) or solid border (`#30`). Changing R8 within a line
  changes the level within that line. The ordinary skew at the edge of
  the display still applies.
- **Measured on 19 December 2026:** LambdaMikel and Claude's
  [CRTC LAB log](https://github.com/lambdamikel/cpc-crtc-lab/blob/70908b5268140ff7d6868ef9dba2cd7a47ef63c8/log/README.md)
  records a Schneider CPC 464 with a CTM 644. Job 16 tested all four
  values with R1=40 and 64. Job 19 switched between the three levels
  within a line using either skew for full picture. In [job 24](https://github.com/lambdamikel/cpc-crtc-lab/blob/70908b5268140ff7d6868ef9dba2cd7a47ef63c8/images/controls.jpg)
  the window vanished with R6=1 or fixed skew 1. The
  [short example](https://github.com/lambdamikel/cpc-crtc-lab/blob/70908b5268140ff7d6868ef9dba2cd7a47ef63c8/images/example.png)
  showed all three levels on that machine and three further Type 0
  CPC 464s. The individual chip markings and Gate Array revisions are unknown.
- **Replayed by** `make -C sim classic-seethru-test`. The production T80
  runs [SEETHRU](../../scripts/diagnostics/seethru/seethru.asm) from
  `#4006`, after the firmware wait. The default build matches the disk's
  489-byte binary. With R0=63, R1=64 and R4=R9=0, the loop writes
  `#00`, `#30`, then `#10` at 12-character intervals. A second build
  substitutes `#20` for `#10` to exercise the other skew from job 19.
  Both runs check the motherboard's Full output with the 40010 and
  early serializers. The `#20` variant skips the leftmost character
  where the line-end border moves. Its exact dot positions are predictions.
  We have no original CPC capture of that modified binary.
- **MiSTer comparison, 26 December 2026:** Build 922 (`cce5947b`),
  CPC 6128, Type 0, 40010, CTM-644. Three native 768 × 273 captures of
  disk option 3 matched. Rows 28–249 each show 12 pairs of eight yellow
  dots and eight picture dots at x=176–367, solid yellow at x=368–559
  and uninterrupted bars on either side. These CTM-644 coordinates
  also match the Full output in simulation. The original CPC photographs
  establish the effect.
  Local record: `local/captures/crtc-lab-2026-12-26/seethru.png`.
- **MODEL LIMIT [C0-R6-SKEW]** The skew taps sample the outgoing odd
  byte. This preserves the terminal border byte when R1 exceeds R0
  (French ACCC §19.2.4 p.196) and suppresses the R6 stripes elsewhere.
  A DE trace against CCLK during skew changes on a known HD6845S or
  UM6845 would distinguish this explanation from other sampling rules.

### C0-R3-JIT

An `OUT (C),r8` lowering R3 to C3 at 0 or 1 gives 4 or 20 black Mode 2
dots on a 40010 (ACCC §14.5.4.1 p.141). The later sample also handles
the wider cuts, including C3=4 (§14.5.1 p.137). See C1-R3-JIT for the
common test and the limits of the timing evidence.

### C0-R3-RESTART

- **Rule:** In the French ACCC §15.3.3 p.151 example, R2 moves from 11
  to 21. At C0=21, C3 reaches the old width of 10. Changing R3 to 1
  gives a fall and a restart about 3.5 Mode 2 dots later, retaining C3.
  The direct OUT in `t33a` arrives after the fall. An OUTI whose write
  crosses into that character gives the same result, although a held
  store is otherwise seen by the comparison (CRTC-HS-WINDOW).
- **Measured, OUTI:** CPC 664, C0-PROBE-6, 24 December 2026, and trial 022 of
  C0-PROBE-3. C is the character in which the new width arrives. The 664 counts
  one more HSYNC only if the old width ends there and C is R2.

  | Row | R2 | R3 | C | C3 in C | One more HSYNC |
  |---|---|---|---|---|---|
  | 07 | 60 | 14 to 15 | 59 | 13 | no |
  | 08, trial 022 | 60 | 14 to 15 | 60 | 14 | yes |
  | 09 | 59 | 13 to 15 | 59 | 13 | yes |
  | 0A | 59 | 14 to 15 | 59 | 13 | no |

- **MODEL LIMIT [C0-R3-RESTART]** At that collision the held R3 waits for the
  board's repeated store, one clock after CLKEN. The first sample then sees the
  old width and the late sample the new one, as after an OUT. No state is needed.
  Making every held R3 wait on C0=R2 during a pulse fits the rows too. It would
  only delay the fall when the new width equals C3 there.
- **Replayed by:** `classic-crtc-probe6-test`, `classic-crtc-probe3-test`,
  `t33a_type0_r3_terminal_write_preserves_c3_overflow`,
  `t33b_type0_r3_terminal_write_earliest_restart_phase`,
  `t33c_type0_r3_terminal_restart_lifecycle`, `crtc-cpu-phase-test`.
  The held 8 to 11 case of `crtc-t80-test` applies the same rule with
  R0=7 and R2=6. This particular width and the monitor pulse it
  produces are model predictions.
- **Open:** The SHAKER DH 0307 OUT arrives after the old fall. The
  AmSpirit RGB trace constrains the gap to 15–18 clocks. The ordinary
  and late samples give 16 clocks. The exact window on a CPC needs a
  scope trace of the pin and the write strobe. The disks count the pulses
  after an OUTI and do not time that gap. A held R3 of 0 or below C3 at
  the collision is not measured. The model ends the pulse, and restarts it
  unless R3 is 0.

### C0-R7-JIT

- **Rule:** The pin onset of an R7 write in the middle of a character is
  separate from the match and from the width count, which starts on the next
  line (ACCC §16.2.1 pp.161-162, §16.4.1.1 p.170).
- **Replayed by:** `type0_r7_off_strobe_publication`, from the two
  mid-character writes of SHAKER DT 02EC and 02ED.
- **Model.** Sample the new logical level at the next character edge.
  The pin follows one 64 MHz clock later. R8 still selects the source
  live. The photographs do not resolve the edge after leaving IVM, on a
  terminal character or in adjustment.
- **Gate Array comparison, 2026-12-23.** Two production GA40010 instances
  received the old and new pins. With R0=63, clear IVM at C0=3 then
  write R7=C4 at C0=12, nine clocks into the character. The first dark
  dot moved from +20 to +76 clocks. With HS at 10 of width 3 and the
  interrupt counter at 31, /INT moved from +4162 to +8258. With 30 it
  appeared only on the new path. A write to R8 exposing an existing
  pulse kept its +10 onset and its interrupt. These scripted strobes
  isolate publication. Measuring /INT across that HS fall on a CPC 664
  would settle the inferred extension.

### C0-R7-ROW-END

- **Rule:** On the last line of a row, the R7 comparison at C0=R0 already
  concerns the next row (ACCC §16.4 p.170). Writing the current C4 to R7 there
  is the C0<2 case of §16.4.1.1 p.170 for the next row, and is blocked.
- **Replayed by:** `t02r1_type0_r7_row_end_write_blocked`,
  `t02r2_type0_r7_row_end_write_nonlast`,
  `t02r3_type0_r7_row_end_write_held_row`,
  `t02r4_type0_r7_row_end_held_write_keeps_next_row`,
  `t02i_type0_interlace_count_boundaries`.
- **Source:** SHAKER 019D photograph on CRTC 0, reading `1E/1E`. Recorded
  in the B6 aperture sweep notes of 2026-11-24. The CPCSyntaxError v0.17.0
  emulator agrees.
- **Open:** Blocking the current row's value, rather than deferring it, is
  inferred from the photograph. If the next row keeps the same C4 (R4=0 or a
  held row), a permitted write can start logical VSYNC immediately. The
  pin rises one clock after the character edge in direct mode. This onset
  is inferred. `b1_type0_terminal_r7_keeps_preorigin_phase`
  checks the four-line pin interval after IVM exit. With R8=0 the pin
  cannot distinguish the field at acceptance. `type0_odd_r7_on_seam`
  checks the incoming odd R7 on changed and unchanged rows.

### C0-VSYNC-ROW-REARM

- **Rule:** An ordinary C4 advance can leave a blocked equality and reach a new
  match on the same edge (ACCC §16.3-16.4.1.2 pp.169-170).
- **Replayed by:** `type0_blocked_vsync_next_row`, from SHAKER 2.7 D/R 02EA BLQ.
- **Open.** The PPI samples bound the onset to this row entry. The
  model reopens on every actual C4 change before comparing the new
  row, including adjustment, origin, interlace and IVM exit. Rewriting
  the same row number does not by itself reopen a match. Inequality
  reopens it on a line start at C9=0 or an R7 write during a pulse.
  While idle, a brief inequality on R7 alone does not clear a block
  (AI 0091). The
  `type0_vsync_permission_*` pairs test this extension. Repeat 02EA
  across these boundaries to distinguish the unmeasured cases.
- **Frozen counter limit.** Set R0=0 at 2/7/10 with R9=7. When C0
  wraps from 255 to 0, a write of R7=2 spanning the following character
  edge consumes the match as C4 advances alone. After restoring R0=63,
  writing R7=3 at 3/7/12 then leaves VSYNC low. Omitting the first R7
  write gives a pulse. Both results are simulations.

### C0-VSYNC-SHORT-LINE

- **Rule:** VSYNC needs C0=2 on the line before C4=R7. Without it the match is
  blocked until C4 or R7 changes. Every C0=0 cancels the state set at C0=2
  (ACCC §13.2.2 p.107, §16.4.1.2 p.170).
- **Model:** The C0 at which the line ends decides, on entry into the row. A
  blocked match uses up the row's VSYNC permission, so nothing else is stored.
- **Measured:** CPC 664, CRTC 0, probe batch Q8 (C0-PROBE-BATCH). R0=1 for four
  microseconds makes a short line just before the C4=R7 row, or one on each side
  of the row start. There is no VSYNC in either case. This holds for R8=0, for
  R8=1 in an odd frame, and for R8=1 in an even frame, where the pin rises half
  a line later.
- **Replayed by:** `classic-crtc-probe-batch-test`,
  `t02l_type0_vsync_requires_preceding_c0_2`,
  `t02o_type0_vsync_blocked_comparison_is_consumed` and
  `t02o1_type0_midpoint_vsync_keeps_row_entry_decision`.
- **Source:** `IMG_5090.jpeg` (C0-PROBE-BATCH).
- **Open:** A line whose C0 wraps from 255 to 0 and ends at C0<2 blocks VSYNC,
  although it passed C0=2 before the wrap. This follows from the general rule
  and is not measured.

### C0-VSYNC-PIN-DELAY

- **Rule.** A row match starts the logical pulse at the seam. A permitted
  R7 write can start it earlier within a line. Only whole lines count
  (French ACCC §16.4.1 p.170). In even interlace the pin follows half a
  line later (§19.7.2 p.219). In odd IVM on an odd row with odd R9 the
  delay is one line (§19.5.2 pp.206–208). Clearing R8 exposes direct VSYNC.
- **Measured:** CPC 664, CRTC 0, probe batch Q7 (C0-PROBE-BATCH), with R9=7 and
  R7=33 in IVM. Without a write, VSYNC lasts until sample 16 in an odd frame
  (`FFFF`) and until sample 15 in an even one (`FFFE`). R8=0 written on the line
  before C4=33, on its first line, or in an odd frame on the line after, gives
  `FFFC`. The pulse then ends one line earlier than the delayed one of an odd
  frame and half a line earlier than that of an even frame, so its line count
  started with the row in both.
- **Measured, writes in the row:** Group F of C0-PROBE-2, IVM with R9=7, on the first
  line of the row, called line n here. The first read of VSYNC comes about 13 µs
  after the write, the next ones every 7 µs. For the write at C0=12, trials 112 to
  123 shift them, which gives one reading per µs.
  - R8=0 at C0=2, 12, 29 or 40: the pin is high from the first read on in both fields
    (094 to 097, 103 to 106), as in the RTL.
  - R7=C4 at C0=12: the pin rises between 94 and 95 µs after the start of line n in
    an even frame, and between 126 and 127 µs in an odd one. The writes at C0=2, 29
    and 40 agree within their 7 µs steps. 098 only shows that the pin is still low
    after 120 µs.
  - R7=C4 at C0=15 of the line after the last one, odd frame: high from the first read
    on with R8=1 (124, 126). With R8=3 (125, 127) it rises between 126 and 133 µs
    after the start of that line.
- **Replayed by:** `classic-crtc-probe-batch-test`, `classic-crtc-probe2-test`.
- **Source:** `IMG_5090.jpeg` (C0-PROBE-BATCH).
- **Model.** Sample the preceding whole-line level at the seam and
  at floor((R0+1)/2) for nonzero R0. A mid-line write therefore reaches
  the delayed pin at the midpoint of n+1 or the start of n+2. The tap
  selection uses parity and R7/R9 at acceptance, with live R8. The
  exact slots and the absence of a midpoint on bare overflow at R0=0
  are inferred. The first 13 µs after the write were not observed.
- **Derived controls.** `t02i_type0_interlace_count_boundaries` uses
  R0=15 and width 1. After a write at C0=5, 6, 7 or 15 the pin rises
  18, 17, 16 or 8 characters after the helper returns and stays high
  for 16. `t09g_type0_interlace_r0_zero_freezes_vsync_count` freezes a
  two-line pulse. After restoring R0=7, the logical fall is at advance
  8 and the pin fall at 12. `t29c_type0_odd_r9_vsync_delay` and
  `t29h_type0_odd_r9_vsync_write` check the odd-field delay.
  `type0_live_vsync_width` checks the pulse counter independently.

### C0-VSYNC-WIDTH

- **Rule:** Type 0 compares the running four-bit C3h with the live R3h
  (ACCC §14.2 p.133). If the comparison has been passed on an earlier line, C3h
  must wrap before the pulse can end.
- **Model:** Type 0 compares elapsed whole lines with (R3h−1) modulo 16.
  Type 1 counts half lines independently.
- **Replayed by:** `type0_live_vsync_width`, from SHAKER 2.7 D/R 02EA.
- **Open:** SHAKER 02EA resolves whole lines. A capture of the physical write
  and clock would settle which edge counts within the line.

## CRTC type 1

### C1-PROBE-2

- **Program:** `scripts/diagnostics/crtc_probe2.asm`, trials 000 to 065 in groups H,
  J to N and P, and picture pages V1 to V7. See C0-PROBE-2 for how to read them.
- **Measured:** The CPC 6128 of C1-R5-ZERO-MATCH, CRTC 1, 2026-12-22. All four
  passes of every row agree, and so do both photographs of each page.
- **Replayed by:** `classic-crtc-probe2-test`, which holds all 66 values and the
  lines of the seven pages.
  All 66 text rows and all seven pictures must match, including the
  intervening line on V2, V3 and V4 (C1-RFD-PARITY).
- **Measurement guide** for the held writes and pictures.

  | Where | What the machine does | Entry |
  |---|---|---|
  | 031, 043, 046, 049, 050 | OUTI at the line end | C1-HELD-ROLLOVER |
  | V1, V3, V4: line 115 | RA 3 is shown twice after IVM is left on an odd raster | C1-RFD-PARITY |
  | V2, V3: line 113. V4: line 117 | RFD retains the old address for one more line | C1-RFD-PARITY |
  | V4: from line 120 | The new address is kept for the following rows | C1-RFD-PARITY |
  | V5: line 119 | R1=70 by OUTI at C0=39 leaves the display open after C0=40. The same write at C0=40 or 41 does not | C1-HELD-ROLLOVER |
  | V6: line 141. V7: line 147 | The additional line already shows the first memory row | C1-ADDED-LINE-COUNT |
- **Source:** `IMG_5135` to `IMG_5150` in
  `local/captures/crtc-probe-disk-2/6128/`.

### C1-PROBE-3

- **Program:** `scripts/diagnostics/crtc_probe3.asm` (disk 3 D10), trials 000 to 036
  and picture pages V1 to V10. See C0-PROBE-3 for how to read them.
- **Measured:** CPC 6128, CRTC 1, 2026-12-23. There are two photographs of the text
  page, and both count.
  - `IMG_5197` comes from the first session, together with the pictures.
  - `IMG_5208` is the second page after a cold boot. The first page appeared, R was
    pressed once, and the next page was photographed. The first one was not.

  Trials 001 to 031 agree. The other six do not:

  | Trial | `IMG_5197` | `IMG_5208` |
  |---|---|---|
  | 000 | `0000 0157 0` | `0000 0137 1` |
  | 032 | `0000 0139 1` | `0000 0138 0` |
  | 033 | `0000 0139 0` | `0000 0138 0` |
  | 034 | `0000 0139 0` | `0001 0138 0` |
  | 035 | `0000 0139 1` | `0001 0138 0` |
  | 036 | `0000 0139 0` | `0001 0138 0` |

  D=1 says that the second pass gave something else, not what. The two sessions
  differ in their start as well as in the R key, so the pages do not show which of
  the two matters. Their titles give one clue. The program reads the status port
  once, while it identifies the chip, and prints it: `ST=20` on `IMG_5197`, inside
  the vertical border, and `ST=00` on `IMG_5208`, outside it.
- **Replayed by:** `classic-crtc-probe3-test`. It holds both pages with their D and
  the ten pictures. `1:page` starts inside the border and compares the first page
  with `IMG_5197`. `1:rerun` starts outside it, runs the first page, presses R and
  compares the second one with `IMG_5208`. `1:rerun+1` does the same with R exactly
  one frame later, and must match all 37 rows of that page.
- **Common readings.** Both runs match trials 001 to 031. The R6 status reads
  are covered by C1-HELD-ROLLOVER and the interlaced VSYNC reads by C1-MID-VSYNC-R8.
- **Known mismatch, first 6128 page.** Against `IMG_5197` the RTL differs on 032 to
  036, where it gives the values of `IMG_5208` from both starts, before and after R.
  `0139` fits a machine that loses one of the two raster steps, at C0=63 or at 87.
  Row 05 of C1-PROBE-6 repeats 035 and gave the same early value on 5 passes at the
  start of one run, then `0001 026F` on the other 43. Its rows 06 and 07 would tell
  the two steps apart, but never varied. The RTL keeps the stable value.
- **Trial 000 takes the field it starts in.** R8=3 at 32/6/62 is row 00 of
  C1-PROBE-7 in an odd field and row 01 in an even one (C1-IVM-STAGE-A-LINE-END).
  Later trials select their field, so the second pass always starts 000 in an odd
  one. An odd start therefore shows `0000 0157 0`, as on `IMG_5197`, and an even one
  `0000 0137 1`, as on `IMG_5208`. `1:page` and `1:rerun` land in the odd field and
  `1:rerun+1` in the even one. The field on the CPC was not recorded.
  A MiSTer has shown both values from cold starts of one build, and the even one
  also after R.
- **Why the replay changed field.** The guest finds the VSYNC edge in steps of 11 µs,
  then of 1 µs a frame, so 1 µs at the start can change the number of frames it
  takes. A hexadecimal letter takes 1 µs longer to print than a digit. When the R6
  status and VSYNC corrections turned eleven masks from `7FFF` to `FFFF`, the first
  page finished 11 µs later and trial 000 ran in the other field. On either RTL,
  exchanging only the printed masks exchanges the field. Any change to a printed
  value can do this again, and then `1:rerun` and `1:rerun+1` exchange their results
  for 000.
- **MODEL LIMIT, start of the replay.** The disk loader and the firmware do not run.
  The test writes the firmware's CRTC registers, then waits for 0 or 10,000 µs. The
  two waits give the ST of the two photographs, but the field and the exact position
  at the start are not known, nor is the moment R was pressed.
- **Pictures.** All ten match. V1 and V2 stop the ink at bytes 40 and 42 (C1-R6-LIVE).
  Rows below are memory rows, eight lines each unless rasters follow. B is the row at
  R12=32h.

  V8 shows a blank second row. The third starts at byte 3E0h for two lines,
  then returns to row zero (C1-MA-SOURCE). On V9 all three staircases advance
  normally (C1-RFD-PARITY). The even arms on V10 keep the base selected
  across the row end (C1-MA-SOURCE). All three run in `classic-crtc-probe3-test`.
- **How the pictures were read.** Each photograph was fitted to the screen memory
  that the program draws, with a smooth surface. Every line was then compared with
  all the memory rows, without using the expected one. All lines agree, except where
  a line borders a brighter one and takes its light. On V3, V5, V6 and V7 the old row
  ends 106.0, 106.4, 114.4 and 114.2 lines after VSYNC, so it lasts two lines after a
  held arm and not three. A blank line shows no address. On V8 the two bars at bytes
  38 and 43 of the third row can only come from the start 3E0h.
- **Source:** `IMG_5197` (rows), `IMG_5198` to `IMG_5207` (V1 to V10) and
  `IMG_5208.jpeg` (rows after R) in `local/captures/crtc-probe-disk-3/6128/`.

### C1-PROBE-4

- **Measured.** CPC 6128, CRTC 1, 23 December 2026. Probe 4 V1,
  `RUN"P4`. Both photographs give `HLLL`, checksum `EAAA`, two passes,
  no changes on any trial. R12 is 00. ST is 20 on IMG_5212 and 00 on
  IMG_5213. The failed controls reject all four predictions printed by
  the original program, including the FPGA result at 3c142228
  (`LHLH`, checksum `88FB`).
- **Short lines.** R0=R9=0, R4=63, R7 initially 2. In even interlace
  the program writes R7=34 on row 12. Trials 00–02 sample VSYNC on
  rows 30–37 with three forms of port B read. All give `FC` (six high,
  two low), then `0000` on 16 reads spaced 32 µs apart. R7=35 and
  no match give exactly the same readings (03–06). A second pulse
  as long as the one in 3c142228 would still be high in those later
  samples. A brief dip between reads is unresolved.
- **Controls.** With interlace off or in an odd frame, R7=34 gives
  `F8 0000` (07, 09). With interlace off, R7=35 gives `FF FFF0` (08).
  With R7 initially 30 in an even frame, writing R8=0 on row 29, 30
  or 31 gives masks `FF00 FF00 0000` (10–12). In the odd frame all
  three give `FF00` (13–15). The remaining short-line trials 16–23
  all give `0000`. The first few rows of the pulse were never read.
  A later start and a longer pulse can both explain the end.
- **Normal lines.** R0=63, an even interlaced start, then R8=0 during
  the pulse. Write R7=32 on its last line at C0=30 through 34
  (24–28). The masks are `0000 0000 FFFF FFFF FFFF`. At 3c142228 the
  first `FFFF` was at 33, one character late.
- **Source.** IMG_5212.DNG and IMG_5213.DNG in
  `local/captures/crtc-probe-disk-4/`. The photographs establish two
  runs. We do not know which key started the second one.
- **Replayed by** `classic-crtc-probe4-test`. P4.BIN on the production
  T80 at 1820deb7 agreed on 17, 20, 21, 24, 25, 27 and 28 only.
  The [revised count](#c1-vsync-r0-zero) and [end of pulse](#c1-mid-vsync-r8)
  reproduce all 29 trials. The fast `type1_vsync_probes` test checks the
  same port B readings at the VSYNC pin for trials 10–15, 25 and 26.

### C1-PROBE-5

- **Measured.** CPC 6128, CRTC 1, 23 December 2026. Probe 5 V1,
  `RUN"P5`. IMG_5214 and IMG_5215 in `local/captures/crtc-probe-disk-5/`
  both give `B680`, two passes and no changes. ST reads 20 then 00.
  Each trial samples port B in two windows of eight character positions.
  Eight runs move the reads one character at a time. Trial 19 moves
  the write instead. Positions are in characters (1 µs).
- **Start and length.** The numbers below are the first high sample
  relative to the matching row and the number of high characters.
  These distinguish a delayed start from a later end in [Probe 4](#c1-probe-4).

  | R0 | Even interlace | Odd interlace |
  |---|---|---|
  | 0 | +1, 33 | +0, 33 |
  | 1 | +1, 33 | +0, 33 |
  | 2 | +2, 49 | +0, 48 |
  | 3 | +2, 64 | +0, 64 |
  | 63 | +32, 1024 | +0, 1024 |

  Trial 02 with interlace off gives +0, 33 at R0=0. Even starts for
  R0=42 and 43 both give +22. The odd start for R0=43 gives +0.
- **Second match at R0=0.** R7 initially 13. Change it to 46, 47 or 48
  during the pulse in even interlace (09–11). The second windows are
  `F0 FF F3`. In particular the match 34 rows after the first gives
  `FF`. A model that waits one character for every even start gives
  `F7` here. The odd controls (12–13) give `FF EF` at 33 and 34 rows.
  An immediate extension on the last count fits both parities. These
  samples cannot exclude a shorter dip between reads.
- **Ordinary lines.** Trial 19 sweeps the R7=32 write of Probe 4
  from C0=28 to 35. The resulting `0F` places the first high sample
  at write position 32, confirming the boundary in Probe 4 trial 26.
- **Replayed by** `classic-crtc-probe5-test`. P5.BIN on the production
  T80 and both runs of the fitted core at 3c142228 gave `9FA2`, with
  differences on 13 trials. The revised timing reproduces all 20
  trials on the T80. The fast `type1_vsync_probes` test also checks the
  VSYNC pin for trials 00–03 and 05–16 at the photographed read positions.

### C1-PROBE-6

- **Measured** on a CPC 6128 with CRTC 1, 24 December 2026. Three
  [Disk 6](../../scripts/diagnostics/README.md#sixth-counter-and-sync-disk-for-the-cpc-664-and-6128)
  runs of 16 passes gave CHECK `78E6`, `B1D3` and `6A12`. No loss
  of lock or third value was reported. See `IMG_5265` to `IMG_5267`
  in `local/captures/cpc-m4-20261224/`. LINE counts half lines.
- **Row 00** writes R8=3 at C0=62. Starting a frame apart gives
  `0000 02AE` and `0000 026E`. The page does not label which field
  started first. Rows 01 and 02 select the fields explicitly and give
  those values in that order (C1-IVM-STAGE-A-LINE-END).
- **Row 05** gave `0000 0271` on passes 1 to 4 and 6 of run 01.
  All other 43 passes gave `0001 026F`. There was a 15-minute wait
  before run 03. One start cannot establish a temperature dependence.
- **Rows 06 and 07** write R0=87 by OUTI at C0=63 on a row's last
  raster. Both fields give `0003 029F`. C4 steps and C9 counts on
  through 31, which costs 24 lines (C1-HELD-ROLLOVER). The page does not
  expose C9 directly.
- **Replayed by** `classic-crtc-probe6-test`. It checks the photographed
  histories against the page checksums, then runs one pass per row and
  both starts of 00. Only the stable result of 05 is required.

### C1-PROBE-7

- **Measured** on the CPC 6128 with CRTC 1 of C1-PROBE-6, 24 December
  2026. One run of 8 passes of
  [Disk 7](../../scripts/diagnostics/README.md#seventh-counter-disk-for-the-cpc-6128)
  gave CHECK `243B`. HISTORY, OTHER and SLIP are 0 on every row. See
  `IMG_5292` in `local/captures/cpc-m4-20261224/`. LINE counts half lines.
- **Rows 00 to 0B** write R8=3 by OUTI on an ordinary row. At C0=62 the
  end of that line is the first one counted in IVM, at 61 the second.

  | Row | Field | R9 | C9 | C4 | C0 | CPC 6128 | The row |
  |---|---|---|---|---|---|---|---|
  | 00 | odd | 7 | 6 | 32 | 62 | `0000 02AE` | runs on |
  | 01 | even | 7 | 6 | 32 | 62 | `0000 026E` | ends |
  | 02 | odd | 7 | 7 | 32 | 62 | `FFFF 026E` | ends |
  | 03 | even | 7 | 7 | 32 | 62 | `0000 02B0` | runs on |
  | 04 | odd | 7 | 6 | 32 | 61 | `0000 026E` | ends |
  | 05 | even | 6 | 6 | 32 | 62 | `0000 026E` | ends |
  | 06 | odd | 6 | 6 | 32 | 62 | `0000 02AE` | runs on |
  | 07 | even | 6 | 6 | 33 | 62 | `0000 02AE` | runs on |
  | 08 | odd | 6 | 6 | 33 | 62 | `0000 02AE` | runs on |
  | 09 | odd | 6 | 5 | 32 | 62 | `FFFF 026A` | ends |
  | 0A | even | 6 | 4 | 33 | 62 | `0000 026A` | ends |
  | 0B | odd | 6 | 7 | 33 | 62 | `FFFF 026E` | ends |

- **Rows 0C to 10** write R0=87 by OUTI at C0=63 on the last raster of a
  row. In MASK `0003`, C4 has stepped by the next reads of VSYNC.

  | Row | Line of the write | CPC 6128 | What follows |
  |---|---|---|---|
  | 0C | end of a row | `0003 029F` | 24 more rasters, the first of 24 µs. C9 did not return to 0 |
  | 0D | end of the frame, R5=0 | `0003 0270` | the length of a frame without the write |
  | 0E | last of 4 adjustment lines | `0003 0278` | the same, with 4 lines more |
  | 0F | last row before R5=16 | `0000 028F` | C4 does not reach 40 in the adjustment |
  | 10 | none, R5=16 | `FFFF 0290` | control: C4=40 after 8 lines |

- **Replayed by** `classic-crtc-probe7-test`, one pass per row.
- **MODEL LIMIT [C1-PROBE-7]** A frame end always wraps C0. Rows 0D and 0E
  measure only that the frame keeps its length. If C0 ran on from 64 to 87
  as line 0, the frame would be 40 µs shorter. If C9 also counted on, it
  would be 24 lines longer. So C0, C4 and C9 return to 0 together. French
  §13.3 p.115 says that C0 can overflow "dans certains cas" and gives no
  exception. The page does not show the address or the picture of the new
  frame. In the RTL it loads R12/R13 and opens the display as usual. An
  additional interlace line is no frame end. A held R0 before it is
  treated as at a row end, which is not measured.
- **Rules:** C1-IVM-STAGE-A-LINE-END for the row ends on entry,
  C1-HELD-ROLLOVER for C9 after a held R0.

### C1-HELD-ROLLOVER

- **MODEL LIMIT [C1-HELD-ROLLOVER]** On C0=R0 the held R0 feeds
  horizontal wrap and the held R5 can arm RFD. Vertical uses the stored
  values through CLKEN. Both stores wait for ENABLE. An enabled R0
  write feeds both comparisons, including the direct pin control where
  ENABLE first arrives at CLKEN (French ACCC §§11.6,13.3,13.6.2
  pp.89–90,115,124).
- **Measured:** CPC 6128, CRTC 1, programs RFDTEST (5506) and RFD1 (5505),
  2026-12-21. The strobe of 5506 starts 7 clocks before the CLKEN of the C0=R0
  line end and arms RFD on 24 of 24 trial frames. The strobe of 5505 starts one
  character earlier and arms on 0 of 162 frames.
- **Measured, other writes:** Group M of C1-PROBE-2, one OUTI each, with the C0 of its
  data strobe. "Early" is the result of a write one character before the line end.

  | Write | C0=62 | C0=63 | C0=64 |
  |---|---|---|---|
  | R0=87 | `03FF 0139`, line extended | `FFFF 0138` | `3FFF 0138`, too late |
  | R4, R7, R9 | early | too late | too late |
  | R5 from 4 to 1 | early `0139` | too late `0159` | too late |
  | R5 from 1 to 0 | early `013E` | too late `0139` | too late |
  | R6 | early | early | early |
  | R8=3 | `0137` | `3FFF 0139` | not tested |

  Neither R5 write therefore changes the outgoing vertical decision.
  For 031 the model advances vertical at 63 and 87, 24 µs apart.
  The R6 aperture remains separate from these deadlines.
- **C9 at a held R0:** At the end of a row, R0=87 by OUTI at C0=63 stops C0 from
  returning to 0. C4 steps, but C9 counts on through 31. So it does on the row end
  before the adjustment (rows 06 and 07 of C1-PROBE-6, 0C and 0F of C1-PROBE-7). C9
  therefore returns to 0 only together with C0. French §13.3 p.115 describes the
  overflow of C0 and says nothing about C9. At the end of a frame the same write
  stops neither (C1-PROBE-7).
- **R6 status:** M048–050 give `FFFF 0138`. Bit 5 is already high at
  the first read near C0=20. On 2026-12-23 a CPC 6128 with CRTC 1 ran trials
  004 to 015 of C1-PROBE-3 (D10). They write R6=C4=35 by OUT and
  by OUTI at C0=0, 1, 2 and 12 of raster 0 and at C0=0 and 12 of raster
  1. All twelve give `FFFF 0138` on both photographed pages, with the
  first read at C0=36 of the line of the write. Page 247 dates the
  update to C0=R0 and the match to C9=C0=0, which fits the row entry it
  draws but not these writes. `classic-crtc-probe3-test` checks both pages.
- **R6 status rule:** The fresh equality that closes display sets bit 5,
  and origin clears it. There is no second latch or line-end sample.
  The reads bound the update between the write and C0=36. The clock
  within that interval and rasters above 1 are inferred.
- **R6 display:** A fresh equality closes display until origin. A
  carried equality does not close it again (039C–039F). Zero separately
  masks paper (§§18.2.3,18.3.3 pp.190,192). Repeating an unchanged
  equality does not retrigger in this model. C1-R6-LIVE gives the byte.
  `type1_r6_status_out`, `type1_r6_status_outi`, t06a–c,
  `crtc-cpu-phase-test` and `crtc-t80-test` distinguish status from
  display.
- **MODEL LIMIT at origin:** `type1_r6_status_origin` compares OUT and
  OUTI of R6=0 at C0=62 and 63 on the last raster of rows 0 and 3. A
  match on the same edge as origin closes display but leaves status
  clear, because p.247 gives C4=C9=C0=0 as the clearing condition. The
  equality is then no longer fresh, so the tail of an OUT does not set
  the bit. Only OUTI at 63 first reaches the bank in the new frame. It
  sets the bit on raster zero, as M049 does on another row. On a frame
  ending on row zero, that launch also prevents paper returning when R6
  is restored. French §18.2.3 p.190 says “jusqu’à C0=R0”, which could
  include this held write in the previous frame and allow paper to
  return. Measure both outputs on a 6128, reading status on raster zero
  after each of the four writes.
- **Held R1:** `type1_held_r1` checks the three V5 positions and the
  following MA. At C0=39 the incoming horizontal comparison takes the
  held 70. At 40 the outgoing address save still uses 40. The chip
  never needs to publish the new register early (§17.1 pp.177–178).
- **Replayed by:** `classic-rfd-aperture-test`, `classic-crtc-probe2-test`,
  `crtc-t80-test`. For R0, `classic-crtc-probe6-test`, `classic-crtc-probe7-test`,
  `type1_held_r0_line_end`, and the short-line and zero-total cases of SHAKER B6.
- **Source:** `IMG_4592.MOV` (5506) and `IMG_4591.MOV` (5505) in
  `local/captures/crtc1-ctm644-20261221/`. For D10, `IMG_5197` and `IMG_5208`
  in `local/captures/crtc-probe-disk-3/6128/`.
- **Open:** The split and publication on the first clock after CLKEN
  are inferred. Compare both vertical steps with a raster marker at the
  second wrap. In the M053 simulation, entry at 32/7/0 followed by exit
  at h=20 retains 7 after the odd lock (`FFFF 0138`) and 6 after the
  even lock (`3FFF 0139`). The original sequence measures `3FFF 0139`.
  Repeat both locks on a 6128 to test entry settling independently of setup.
  R2 has its own rule (CRTC-R2-HELD-WRITE). B6C1 (`IMG_4587.jpeg`) and SHAKER
  019D also show that a held R7 write waits.

### C1-R6-LIVE

- **Rule:** A write to R6 changes paper from the next even byte: the first byte of
  the same character for an OUT, of the next one for an OUTI. This holds for the
  close at C4=R6 and for the start and end of the R6=0 mask.
- **Measured:** CPC 6128, CRTC 1, pages V1 and V2 of C1-PROBE-3 (D10), 2026-12-23.
  OUT at C0=20 stops the ink at byte 40.0, OUTI at C0=20 at byte 42.0.
- **Measured:** Logon System's SHAKER 2.7 photographs of an original CPC with
  CRTC 1, read as in C0-R6-CHAR.

  | Page | First write | Photograph |
  |---|---|---|
  | 009D | R6=0, C4=C9=0, C0=9 | stops at 18.0 |
  | 009F | R6=0, C4=C9=0, C0=7 | stops at 14.0 |
  | 009E, 00A4 | R6=0, C4=0 C9=1, C0=9 | stops at 18.2 and 18.2 |
  | 00A5 | R6=C4=9, C0=4 | stops at 8.3 |
  | 00AE | R6=C4=37 in adjustment, C0=4 | stops at 8.0 |
  | 00AC | R6=0 then FFh every 4 characters, C4=38, C0=4 | off 8.0, on 16.2, off 24.1, on 32.3 |

- **Bounds.** An OUT is on the bus from +9 and the even byte is fetched at +44. An
  OUTI is held until after the next CLKEN, and the odd byte fetched on that edge
  still shows ink. The change reaches the Gate Array inside those intervals.
- **MODEL LIMIT [C1-R6-LIVE]** R6 and C4 are compared on every clock, so paper
  changes one clock after the write is enabled. The internal clock is not measured,
  nor the effect on CURSOR. Status bit 5 records the same match (C1-HELD-ROLLOVER)
  and rises with it.
- **Replayed by:** `classic-crtc-probe3-test` (V1, V2) and `classic-r3-position-test`,
  which makes the writes of each SHAKER page at the same C4, C9 and C0.
- **Source:** `IMG_5198`, `IMG_5199` and the `AP_CRTC1_B`, `C`, `D`, `E`, `F`, `I` and
  `K` photographs under `images/cpc/CPC/` on the SHAKER site.

### C1-HSYNC-INFINITE

- **Rule:** When C0=R2 at the character where C3 reaches R3, HSYNC does not end.
  R0=R2=0 with R3l=1 therefore gives an endless HSYNC
  (ACCC §15.3.2 p.150, §15.3.4 p.152).
- **Measured:** SHAKER 2.7 page 01F4 (BR/E, "R52 INC IN HSYNC") reads `#FF` on
  an original CRTC 1. R52 does not overflow within a 3328 us window.
- **Replayed by:** `t09m_type1_r0_zero_r2_zero_infinite_hsync`. The control is
  `t09n_type1_r0_one_r2_zero_hsync_still_ends`.
- **Source:** Logon System photograph of that SHAKER page.

### C1-HSYNC-RESTART

A simultaneous start and end keeps HSYNC high and restarts the Gate Array
delay once (ACCC §15.3.4 p.152). The diagram relocates R2 in advance.
The same rule for a late match is inferred. A sampled match must clear
before another sample in the same character can restart the delay.

With R0=7, R2=6 and width 14, a stock `OUT (C),C` writing 8 on the
second visit to C0=6 produces a second four-character monitor pulse
without incrementing R52. The Type 1 direct collision in `crtc-t80-test`
checks that the pulses start eight characters apart, that the second
lasts four uninterrupted characters and that R52 stays fixed. A monitor
sync trace or a mode change needing that second pulse would test the
inference on hardware. R52 alone cannot.

### C1-R3-JIT

The 40010 intervals on Type 1 are 3 and 19 black Mode 2 dots for direct
cuts to 0 and 1 (ACCC §14.5.4.3 p.142). The starred zero at C3=4 shares
the cut timing with width 4 in §14.5.2 p.138. The exact pin phases on
either chip remain unmeasured.

`classic-mode-boundary-test` checks the dots and their lit neighbours,
then the pin widths at C3=2 and 4. The 40010 starts monitor sync after
120–124 clocks (§9.3.1 p.52) and a raw fall before six characters ends
it (§14.4 pp.134–135). Adding that delay to the documented JIT durations
gives raw widths of 140–148 and 268–276 clocks. At C3=4, the increase in
monitor duration over preset 4 is 12–20 clocks on Type 0 and 8–16 on
Type 1. Comparing the difference avoids assuming an exact GA phase.

**Model discrepancy, 23 December 2026.** In Raw CRT the simulated 40010
emits 129/133 clocks at preset 4 and 145 on either chip after the cut.
All three values are three clocks below the corresponding lower bounds
on p.135. This also occurs at width 2 (1/5 clocks preset and 17 after
the cut). Compare the GA delay with the decap circuit and measure both
pins on a CPC before adjusting the absolute timing. At width 4 the
extended pulse also crosses the Full filter's byte-delay threshold,
moving its output eight dots earlier. The test measures native GA
timing, independently of that display policy.

### C1-R3-ZERO

- **Rule:** R3=0 set by an OUTI on C0=R2 prevents the pulse, and restoring R3
  later does not start it (ACCC §14.5.4 p.140, §14.6 p.143).
- **Measured:** Stock CRTC 1, SHAKER BI 01E2. The paper is continuous. The OUTI
  at address 5AFA writes 0 on C0=R2, and the one at 5AFC restores 14.
- **Replayed by:** `crtc-t80-test`, case "Type 1 SHAKER BI 01E2 OUTI R3=0".
- **Source:** <https://shaker.logonsystem.eu/images/cpc/CPC/BI_CRTC1_E.webp>
- **Open:** The timing at the CRTC pins is inferred from the program.

### C1-VSYNC-R0-ZERO

- **Measured.** [Probe 4](#c1-probe-4) rules out the sustained restart
  previously predicted for R7=34 on row 12. [Probe 5](#c1-probe-5)
  separates the rise from the duration. A new pulse spans 33 characters
  at R0=0 and 1. At R0=2 it spans 49 in even interlace and 48 in odd.
- **Model.** Count 32 half-lines. Count each character edge once if
  it enters C0=0 or leaves C0=floor(R0/2). These coincide at R0=0.
  A wrap from 255 still enters C0=0. For a natural start, counting
  begins after the next character edge. This loses one count only
  when the next edge itself would count. A direct R7 write includes
  the partial line (French ACCC §§13.3,14.2,16.4.2 pp.115,133,171).
  A fresh match on the last count extends the pulse in either parity.
- **Model limit.** The two 6128 disks constrain the sampled levels.
  They cannot show whether a shorter dip occurs between reads or how
  the chip suppresses the first count. The earlier measurements below
  shorten lines during an existing pulse.
- **Measured:** SHAKER AI 008D on an original CRTC 1. VSYNC is high in all four
  PPI port B bit 0 samples, in both the R0=0 and the R0=1 group. It stays high
  after R0 is widened.
- **Measured.** C1-PROBE-2. R0=0 for 32 µs from C0=0 of line 4
  of VSYNC ends the pulse before line 9 (060, `0000`; `FFFC` without the write).
  R0=0 at C0=10, so that C0 wraps from 255, shortens it too (061, `FE00`).
  The line counts are `0119` and `012F` respectively.
- **Measured.** C1-PROBE-3 sweeps the duration. R0=0 for 14, 16 and 18 µs gives
  `FC00 012B`, `F000 0129` and `C000 0127`, and R0=1 for 32 µs gives `0000 0129` (028
  to 031). The RTL agrees with all four.
- **Replayed by:** `classic-crtc-probe2-test`, `classic-crtc-probe3-test`,
  `t02n1_type1_ai_short_line_vsync_samples`. The control is
  `t02n2_type1_r0_one_vsync_expires`.
- **Source:** `images/cpc/CPC/AI_CRTC1_A.webp` on the SHAKER site.
- **Open.** The readings exclude a hold. They do not establish the
  internal clock or the exact expiry. The AI replay predicts the logical
  fall 386 and 409 characters after the first R0 write for 0 and 1
  respectively. Sweep the phase of restoring R0 to check the tick model,
  including in interlace.

### C1-VSYNC-DELAY

- **Rule:** The Gate Array black of an ordinary type 1 VSYNC starts one Pixel-M2
  after that of type 0 (ACCC §16.2.1 pp.161-162). Both edges are published four
  64 MHz clocks later, so the width is unchanged.
- **Replayed by:** `ga40010-test`.
- **Open:** This places the visible edges and does not claim a physical delay
  line. The absolute onset of R7.JIT is not settled. On the last line of a row, R7=C4
  by `OUT (C),r8` starts VSYNC up to C0=63 and not at C0=64 (trials 023 to 026 of
  C1-PROBE-2). By OUTI it does at C0=62 and not at C0=63 (033, 034).

### C1-MID-VSYNC-R8

- **Rule:** VSYNC starts at the half-line in an even frame only while R8 is 1 or
  3. With R8=0 it starts at C0=0, whatever R8 was before (ACCC §19.7.2 p.219).
- **Measured:** CPC 6128, CRTC 1, probe disk V2, Q10, 2026-12-22. An even frame
  ends with R8=1, then R8=0 is written in row 1 of the next frame. The next VSYNC
  is seen on line `013C` for R5=3, `013D` for R5=4, `013B` for R5=2 and `0141`
  for R5=8. A half-line start gives one line more in each row. With R5=4 and R8=0
  throughout, it is seen on line `013C`.
- **Replayed by:** `classic-crtc1-probe-test`, `classic-crtc-probe2-test`.
  `t28k_type1_vsync_after_interlace_off`
  tests the rule at the CRTC pins.
- **Source:** `IMG_5088.jpeg` in `local/captures/crtc-probe-batch-20261222/`.
- **Measured, R8=0 on the line where C4 reaches R7:** Trials 015 to 022 of C1-PROBE-2,
  even frame. At C0=1, 12, 29, 31 and 32 there is no VSYNC (`0000`). At C0=40 there is
  (`FFFF`).
- **Measured, disk 3 D10:** The same CPC 6128, 2026-12-23. Both result pages
  agree on these rows. R0=63, even frame, VSYNC bits in port B:

  | Trial | Write or read | Result | Meaning |
  |---|---|---|---|
  | 016 | R7=33 at C4/C9/C0=33/2/40 | `FFFF` | High at the first read 44 characters later, before the middle of 33/3 |
  | 017 | R8=0 at 8, back on at 20 | `FFFF` | Leaving interlace neither starts VSYNC nor uses up the match |
  | 018 to 024 | R8=0 at 33 to 39 | `FFFF` | The middle has already passed |
  | 025 to 027 | PPI reads that bracket the start | `3FFF` | The third read in 025 spans C0=31 and 32 and sees the pin high |

- **Model.** Compare C0 with floor(R0/2) and take the result into
  the next character. This places the even start at C0=22 with R0=42
  or 43 and one row later at R0=0 ([Probe 5](#c1-probe-5), French ACCC
  §§16.5.2,19.7.2 pp.173,219). At R0=63 the match is pending on entry
  to C0=32. R8=0 written during that character can still cancel it.
  The production T80 tests leave clocks 10 to 26 for the rise. The
  model uses 17, where HSYNC reopens its comparison (C1-R3-JIT).
- **Model limit.** End the pulse on the edge entering C0=32, 16 lines
  later. This gives 1024 high PPI samples and allows the direct R7
  write in Probe 4 trial 26. The logical width is 17 master clocks
  short of 16 complete lines. For a write changing R7 after that
  character begins, assume a new match starts at once and counts its
  line from C0=0 (§16.4.2 p.171). A change away from equality cancels
  the pending pulse. Both disks switch off interlace before testing
  the write at 32. A sweep with R8 still set would test this order.
- **Replayed by, D10:** `classic-crtc-probe3-test` runs the guest on the T80.
  The `type1_mid_*` vectors repeat these writes at the CRTC
  pins and accept any start between clocks 10 and 26.
- **Source, D10:** `IMG_5197` and `IMG_5208` in `local/captures/crtc-probe-disk-3/6128/`.
- **Open.** The clock inside that window, and the end of a pulse that a late W7
  started. Sweep the last PPI read of such a pulse across lines 15 and 16: a
  fall at C0=0 confirms the count above, a fall in the middle means that the
  half line before the write is not counted. A matching W7 at C0=40 during a
  pulse that ends on the next line shows whether the equality is used up
  (CRTC-VSYNC-ACTIVE-MATCH). [C1-PROBE-4](#c1-probe-4) measures the R0=0
  case. The R0=63 timing window alone does not predict those readings.

### C1-R7-IMMEDIATE

- **Rule:** In direct mode changing R7 to match C4 starts VSYNC at once, also on a line
  change within the row (ACCC §16.4.2 p.171).
- **Measured:** CPC 6128, CRTC 1, program B6C1, 2026-12-21. C9=3 gives
  `11100011` and C9=7 gives `11011001`, on both passes A and B.
- **Replayed by:** `crtc-t80-test`, cases "B6C1 nonterminal fifth-us OUTI" and
  "B6C1 nonterminal later write in the same character".
- **Source:** `IMG_4587.jpeg` in `local/captures/crtc1-ctm644-20261221/`.

### C1-IVM-STAGE-A-LINE-END

- **Rule:** When the first stage of an R8 toggle falls on a line end, the
  counters use the new mode on that same edge. In IVM, invert the base
  raster low bit on odd rows with even R9. The inversion tracks R9.
  Count by two modulo 32 and retain the base low bit on row advance.
- **MODEL LIMIT [C1-IVM-STAGE-A-LINE-END]** On the second edge of entry,
  frame parity and the base low bit both take their logical AND before
  counting. Exit removes the inversion. See C1-RFD-PARITY for V1/V3/V4.
- **Row end on entry:** If the first edge that sees IVM ends a line, the row
  ends only if the IVM comparison matches and bit 0 of C9, before the
  odd-row inversion, equals the frame parity. French §19.8.2 p.226 leaves
  parity out ("test C9/R9 Hors Parité"). The CPC includes it on this edge.
  One character later parity has settled and the two bits agree, so the
  second line end needs no extra term. The RTL limits the term to the entry
  edge because a v3 snapshot restores C9 and not the frame parity.
- **Measured:**
  - A photograph of SHAKER B9 page B on a physical machine shows
    `FRAME SIZE=#2740` for a toggle at C0=#3F, one line less than `#2780`.
  - Rows 00 to 0B of C1-PROBE-7, on a CPC 6128. Three other forms were
    tried: C9 against R9 with its bit 0 replaced by the frame parity, C9
    with the opposite parity against R9, and the comparison without IVM in
    odd frames only. They contradict three, seven and seven rows. Row 04
    shows that parity has settled by the second line end.
- **MODEL LIMIT [C1-IVM-STAGE-A-LINE-END]** The frame match and the address
  save at C0=R1 use the same comparison. The rows measured only end
  ordinary rows. In an even frame with R4=2, R5=3 and R9=6, R8=3 at
  C4/C9=2/5 therefore starts adjustment one line later for a write at
  C0=62, where 5 settles to 4, and for one at 63, where bit 0 of 5 differs
  from the parity.
- **Replayed by:** `classic-crtc-probe7-test`, `classic-crtc-probe6-test`,
  `classic-crtc-probe3-test`, and in `crtc-test` `type1_ivm_entry_row_end`, the
  frame size check of the `t21` vectors, `type1_live_r9`,
  `type1_terminal_entry_settle` and `type1_legacy_odd_wrap`.
- **Open:** ACCC §19.5.3 p.210 gives both parity stages and §19.8.2 p.226 counts
  when C0 returns to 0. Neither orders a stage and a line end that coincide, so
  the order is inferred from the frame lengths.

### C1-ADDED-LINE-COUNT

- **Rule:** Every even interlace frame gains one physical line after its R5
  lines, if any. C4 does not advance once more on it when R9+1 is a multiple of
  R5. The RTL lets the line continue the ordinary C9/C4 count: "le CRTC complète
  les lignes C4/C9 selon le mode de comptage en vigueur" (ACCC §19.6.2 p.217).
- **Measured:** CPC 6128, CRTC 1, probe disk V2, Q10, 2026-12-22. R4=38, R9=7,
  R8=1. With R6=40, status bit 5 is 1 only if the additional line has C4=40. It
  reads `0000` for R5=2, 3 and 4, and `0C00` for R5=8, where the last R5 line ends
  a row. The next VSYNC is on lines `013B`, `013C`, `013D` and `0141`, one line
  more than R5 alone gives.
- **Replayed by:** `classic-crtc1-probe-test`, `classic-crtc-probe2-test`. `t28a` to
  `t28j` test the count,
  duration and VSYNC at the CRTC pins, also in IVM.
- **Source:** `IMG_5088.jpeg` in `local/captures/crtc-probe-batch-20261222/`.
- **Measured in IVM:** Trials 002 to 005 and pages V6 and V7 of C1-PROBE-2. With R9=5
  and R5=2, C4 does not reach 40 on the additional line (002, `0000`) and RA is 4
  there. With R9=6 and R5=7, C4 has reached 40 before it (005, `FC00`) and RA is 1.
  Both fit the ordinary count of the table below. The line already shows the first
  memory row of the next frame. The model ends the C5 count and clears
  adjustment on entry to this line. Only its end captures the next field.
- **Open:** C9 on the additional line outside IVM. ACCC p.217, and p.218 for CRTC 2,
  say that C4 advances once more when R9+1 is a multiple of R5. C4/C9 on the
  additional line, computed for R4=2 and R8=3 (the probes use R4=38 and R4=8):

  | R9 | R5 | Ordinary count (used) | Literal condition, C9 forced to 0 |
  |---:|---:|---|---|
  | 5 | 2 | 3/4 | 4/0 |
  | 6 | 7 | 5/1 | 5/0 |

  The measurements exclude the literal condition for R9=5, R5=2 (002 and V6).

### C1-ADJ-MATCH

- **Rule:** With R5>0, a C4=R4, C9=R9 match during adjustment does not affect
  C5. C4 advances "sans tenir compte de R4" (ACCC §11.2.4 p.85).
- **Measured:** C1-PROBE-2, R4=38, R9=7, R5=12, R8=0. R4=39 written at C0=12 or 63 of
  the first additional line (007, 008) gives the next VSYNC on line `0144`, as
  without the write (006). It would be `014C` if C5 restarted at the match.
- **Replayed by:** `classic-crtc-probe2-test`.
  `t08s_type1_positive_r5_reentry_origin_delay` for IVM.

### C1-R5-ZERO-MATCH

- **Rule:** With R5=0, C5 loops and C4 keeps counting during adjustment. When a
  line ends with C4=R4, C9=R9 and R5=0, the frame ends and adjustment is off
  (ACCC §11.3.2 p.87). It does not matter on which line or C0 R5 became 0. The
  ACCC describes the adjustment as continuing after R5=0. The measurements agree
  up to that match and show that the match ends it.
- **Measured:** CPC 6128, CRTC 1, R8=0.
  - Probe disk V2, 2026-12-22. Q9 clears R5 at C5=0 with C0=12, C5=1 with C0=12
    and C5=3 with C0=0, 12, 40 and 62. The next VSYNC is on line `013C` in all
    six rows. Q11 clears it on later rows, at C5=0, 1, 5 and 7 with C0=12 and
    C5=4 with C0=0, 12 and 62. It is on line `0140` in all seven rows. If
    adjustment stayed on, it would be on `0141` and `0145`.
  - Q20-C0, Q20-WAIT and the stock readouts, 2026-11-29.
  - Q20-R5-10, 2026-11-29: cadence of 43 lines.
  - ARM2, 2026-12-21: cleared at C5=3, C9=3, C0=8.
  - ARM3, 2026-12-21: R4=12, cleared at C5=1, C9=1, C0=2.
  - SHAKER B1 00D6 and 00DE: ending lines with C5=2, 4 and 6, at C0=8.
  - SHAKER E 02CA to S 02D3: cleared exactly at C0=R0, reads `4E40`.
  - SHAKER CE 02C9: cleared at C5=0 with C0=2, 45 and 57, reads `0080`.
- **Replayed by:** `classic-crtc1-probe-test` runs the original program for Q9 and
  Q11. The others rebuild one consequence of a result at the CRTC pins:
  `t08j_type1_r5_zero_counts_until_q20_rematch`,
  `t08x_type1_q20_positive_r5_completes_before_rematch`,
  `t08s_type1_positive_r5_reentry_origin_delay`,
  `t08t_type1_r5_zero_terminal_write_retires_adjustment_state` (the frame origin
  that S 02D3 needs, not its `4E40` readout),
  `t08u_type1_later_terminal_r5_clear_preserves_b1_origin` (the 338-line frame of
  one B1 clear, not the photographed stripes),
  `t08v_type1_r5_zero_first_count_during_vsync`,
  `t08w_type1_r5_zero_after_deferred_adjustment_row`,
  `t08y_type1_r5_zero_arming_c9_3_and_changed_r4`.
- **Source:** `IMG_5088.jpeg` in `local/captures/crtc-probe-batch-20261222/`. Runs
  `shaker-c1-q20-stock-20261129`, `shaker-q20-wait-20261129`,
  `shaker-q20-stock-readouts-20261129` and `shaker-q20-r5-10-20261129`.
  `IMG_4585.jpeg` (ARM2) and `IMG_4586.jpeg` (ARM3) in
  `local/captures/crtc1-ctm644-20261221/`.
- **Measured in interlace:** Trials 009 to 014 of C1-PROBE-2, even frames. The match
  ends the frame with R8=0 (`013C`), with R8=1 one line later, which fits the
  additional line (`013D`), and with R8=3 (`0138`). R5=9 written after the match does
  not bring adjustment back.
- **Measured with a later R5:** Trials 062 to 065 of C1-PROBE-2, R8=0. R5=10 or 1 is
  cleared on the first additional line, and R5=13 written after the match does not
  bring adjustment back either (`0140`).
- **Also replayed by:** `classic-crtc-probe2-test`.

### C1-MA-SOURCE

- **Rule.** Row zero loads each line from R12/R13. On later rows R12/R13
  stay selected only after an RFD arm. An ordinary row end that allows
  saves ends the selection, whether or not C0 met R1. With no save, the
  next row shows the last VMA' (French ACCC §§11.6,17.4.2,20.3.2
  pp.89,184–185,242). An even arm forbids saves, so the selection then
  lasts until the frame ends.
- **Measured on 2026-12-23.** CPC 6128, CRTC 1, third probe disk (D10),
  pictures V8 and V10. Digits are memory rows, one per displayed row.

  | Picture and band | Setup | Rows |
  |---|---|---|
  | V8 | R1 moved behind C0 on the last raster of row zero | Row one is blank. Row two starts at 3E0h and the moved base never appears |
  | V10, 2 | R1=70 throughout | `055` |
  | V10, 3 | The same with IVM on the first three rows | `0555` |
  | V10, 4 | Even held arm on the last raster of row one | `0100` |
  | V10, 5 | The same in IVM on raster 6 with R9=7 | `0100` |
  | V10, 6 | Even arm on 1/0, then R1=70 across the end of row one, R12=32h for the fourth row | `0 1/0 0B0` |

  Bands 4 and 5 show one line of row two before the base returns. The
  missing right marks on the four short rows show an even field.
- **What this corrects.** Page 89 says that the source stays live when
  the save condition on the last raster is not met, and exempts R1
  above R0. V8 shows the same release for an in-range R1 that C0
  missed. Page 90 says that an arm on C9=R9 disables R12/R13. It
  describes the second frame, which saves. Bands 4 and 5 show that the
  even arm does the opposite.
- **Model limit.** Four parts are inferred.
  - An odd arm on the last raster is released (p.90, case 2). The disk
    has no such arm away from origin.
  - The row end is the comparison that counts C4, on the live R9. In
    IVM it ignores parity (§19.8.2 p.226). Band 5 is the only
    measurement that separates the two comparisons, and only for an
    even arm. An R9 write on that same character is untested.
  - An enabled R5 write on the last raster reaches the first reload.
    The disk used a held OUTI, which misses it (C1-RFD-PARITY).
  - The R0-widening arm follows C1-RFD-R0-WIDEN.

  Bare 255→0 can load the base even after a save on row zero, but only
  a true horizontal wrap restores VMA' or opens horizontal display.
  Forward enabled R12/R13 writes on all base loads. A base load alone
  never changes VMA'. Keep the separate row-one adjustment rule of
  §11.2.4 p.85.
- **Tested by.** `type1_missed_r1` for V8 and `type1_even_arm_row_end`,
  `type1_even_arm_ivm_row_end` and `type1_even_arm_wide_r1` for bands
  4 to 6, with the same writes on a shorter frame. In `crtc-t80-test`, move R1 from
  40 to 20 at 0/7/30, restore 40 at 1/0/13 and write R12=10h at
  1/2/12. MA is 3618h at 1/0 and 1/3, the previous frame's final save.
  R1=36 saves 3024h instead. R1=64 or an odd arm at 0/7/63 also gives
  3618h. `type1_odd_arm_row_end`, `t13c` and `t13n` hold the odd
  controls. `type1_row_zero_overflow` distinguishes the two wraps.
- **Checks in IVM.** An ordinary frame saves 34B0h, then R1=70 and
  R12=10h. `type1_ivm_wide_r1_r9_7` and `type1_ivm_wide_r1_r9_6`
  predict 1000h on row zero and 34B0h on rows 1–5 in both fields. An
  R1 of 40 on row six then saves 34D8h. `type1_ivm_missed_r1_r9_7` and
  `type1_ivm_missed_r1_r9_6` bring R1 into range behind C0 on the last
  raster of row zero. Row one shows 34B0h in both fields.
- **Source:** `IMG_5205` (V8) and `IMG_5207` (V10) in
  `local/captures/crtc-probe-disk-3/6128/`.
- **Open.** Arm on the last raster of a middle row in an odd frame, held
  and enabled. Repeat bands 3 and 5 in an odd field and with R9=6.

### C1-RFD-PARITY

- **Rule:** The frame parity at the moment RFD arms decides whether VMA' is
  saved. An IVM toggle later in the frame does not change it
  (ACCC §11.6.2 p.91).
- **Measured on 2026-12-21.** CPC 6128, CRTC 1, RFDTEST. After an odd
  arm, row 5 shows both bars even with the R8=3 then 0 toggle on 4/2.
  This fits a save of 3028h on 4/7 in both trials.
- **Film recount on 2026-12-23.** On 12 usable frames, the excess
  height of the lower left bar relative to the right gives a median
  of 5.79 rasters for green and 5.85 for red. Measure the rising edges
  relative to the common bottom and use the 32-line separation of
  corresponding upper and lower bars for pitch. Six extra rasters
  favour 4/2 as the first reload. A 4/1 reload would give seven.
  The film cannot identify the addresses directly.
- **Model limit.** A held R5 arms at the step but misses that reload.
  Enabled R5 retains the immediate reload (§11.6.3 p.92). At 5506
  both cases predict 30A0h on 4/1, 3000h on 4/2–7, 3028h on 5/0.
  At 5505 they retain 30A0h through 4/7 and give 30C8h on 5/0.
  On an odd frame a held arm at 3/6 can lose the new base to the
  3/7 save before the first reload. Compare enabled and held writes
  at 3/6 and 3/7 with individual raster tags on the machine.
- **Replayed by:** `classic-crtc-probe2-test`,
  `t13r_type1_rfd_arm_parity_survives_mid_frame_ivm_toggle`,
  `classic-rfd-aperture-test`.
- **Source:** `IMG_4592.MOV` in `local/captures/crtc1-ctm644-20261221/`, control
  frames `f_0100` and `f_0119`, test frames `f_0038`, `f_0086`, `f_0134` and
  `f_0153`.
- **Measured:** Pages V1 to V4 of C1-PROBE-2. Row 2 is even. V1,
  V3 and V4 enter IVM on row 5 with R9=6 and leave it on raster 3 with R9=7.
  - RA 3 appears again on the next line, with or without RFD. The model
    removes the inversion on W9, exposing 2 before the ordinary increment.
  - R5=1 at C0=63 of line 112 (V2, V3) or 116 (V4) shows the first memory row from line
    114 or 118 on. The intervening line still shows the old one.
  - All following rows show the first memory row on V2, V3 and V4, so also when RFD is
    armed after the exit (V4).
- **Open:** Whether that exit makes the frame odd at all. If it does not, V4 is an even
  arm, and V3 and V4 say nothing about an odd frame. That the save of VMA' is
  suppressed is one explanation of the constant memory row, a repeated reload is
  another. Two more points are inferred. Arming in an even frame keeps the save
  suppressed if the parity later turns odd. The same rule applies when an R0
  widening arms RFD.
- **Measured at origin on 2026-12-23.** CPC 6128, CRTC 1, third probe
  disk (D10), picture V9. An OUTI writes R5=1 at 5/7/63 with R4=5 and
  R5=0, on the last character of an odd frame and then of an even one.
  All three bands read `012345`. The rows advance normally in the frame
  after either write. No separate thin line shows above the last band,
  which would have meant that the first write delayed the second frame.
- **Model limit at origin.** The picture cannot tell a cancelled arm
  from one that missed. The model lets origin clear it, because the
  same held write arms on other line ends (RFDTEST, and V2 to V4 of
  C1-PROBE-2). Every arm yields to origin, including an R0-widening one.
- **Tested by** `crtc-t80-test`, with the OUTI seven clocks before CLKEN
  at 5/1/63, R9=1 and base 3000h. After even and odd frames alike,
  rows 1–5 start at 3028h, 3050h, 3078h, 30A0h and 30C8h.
- **Source:** `IMG_5206` in `local/captures/crtc-probe-disk-3/6128/`.

### C1-START-COMPARE

- **Rule:** On C0=R0, an R4 or R9 write does not cancel adjustment (ACCC §11.2.4
  p.85), an R5 write from zero arms RFD (§11.6 pp.89-90), and an R0 write that
  widens the last line of the frame extends it (§13.7.1.2 p.126).
- **Model:** Sample the frame pair and zero R5 only on a terminal
  character, on the first clock after CLKEN. Include stores enabled
  on that clock. A later W0 shortening cannot reuse the previous line’s
  zero. An R8 transition discards the opening frame comparison.
- **Tested by:** `t08n`, `t08o`, `t08w` `t13e` to `t13m` and
  `type1_shortened_line` in `crtc-test`, plus `classic-rfd-aperture-test`.
- **Open:** The ACCC gives the outcomes, not the sampling instant. The CPU cannot
  write twice in one character, so it cannot show the difference.

### C1-RFD-R0-WIDEN

- **Rule:** Widening R0 on C0=R0 of the last line of the frame does not end that
  line. At the real line end, RFD arms if C9 differs from R9. If only C4 differs
  from R4, it arms on an even ParityFrame only (ACCC §13.7.1.2 p.126, §13.6.2
  p.124).
- **Model limit.** The comparison with R9 includes parity in IVM, and this arm
  always reloads R12/R13 at once. No measurement covers it. The row-end
  release of C1-MA-SOURCE then applies as for an R5 arm.
- **Measured on another line:** Trials 027 to 029 of C1-PROBE-2. R0=87 by
  `OUT (C),r8` at C0=62 or 63 extends an ordinary line of a row (`03FF 0139`). At C0=64
  it is too late (`3FFF 0138`).
- **Replayed by:** `t13e` to `t13m` and `t13o` in `crtc-test`,
  `classic-crtc-probe2-test`.

## CRTC type 2

### C2-RESET-BANK

- MODEL LIMIT [C2-RESET-BANK] The Type 2 bank clears on board reset
  and stays clear while another chip is selected. The
  [Motorola MC6845 data sheet](https://www.theoddys.com/acorn/the_6845_crtc/MC6845%20Motorola%201988.pdf#page=9)
  (1988, p.3-1782, RESET item c) specifies retention of control registers.
  Resetting the chip and switching machines currently share one input.
- Keep the existing boot behaviour pending a check of the CPC reset
  wiring and a warm reset before firmware reprograms the chip. Compare
  the first address and sync periods after reset with distinct R12/R13
  and R0 values. A snapshot load supplies its own register image.

### C2-R1-LIVE

- Longshot, French ACCC v1.11 §17.3 p.181. The first live C0=R1
  match ends display for the line. §17.5.1 p.187 shows OUT R1,0
  still giving border at C0=0 and missing at C0=1. The address
  transfer has its own deadline. Moving R1 away at C0=R1 still saves
  the pointer using the old R1 (§17.4.3 p.186).
- MODEL LIMIT [C2-R1-LIVE] treats moving R1 onto the current C0 after
  entry as too late for the address save. Page 186 shows only the
  opposite direction. Page 181 allows repeated matches on one line
  without specifying this deadline.
- HARDWARE VERIFIED [C2-R1-LIVE] for the visible bands. Logon System's
  original Type 2 CPC SHAKER photo `AO_0098_G.webp` shows solid red,
  green and red bands followed by the checker strip. The private
  2026-12-23 replay runs the SHAKE27A loop at &52FF. The four groups
  write zero at C0=62, 63, 0 and 1. The third must hide the text
  from the first byte, while the fourth must allow ink.
- MODEL LIMIT [C2-R1-LIVE] compares stored R1 one clock after loading
  it, including nonzero matches and deferred OUTI. This moves a live
  DE fall one 64 MHz clock later than comparing the incoming data.
  On the board OUT and OUTI now close at +10 and +2. Even the latest
  Fast match at +42 precedes the 40010's first byte sample at +44.
  The still cannot locate the DE edge. Probe /WR, CCLK, DE and RGB
  for OUT and OUTI moving R1 from 8 to 4 at C0=3, 4 and 5 on C9=R9.
  Record MA at the next line too.
  `crtc2-board-test` checks both byte samples, RGB and next-row MA
  for zero, nonzero and a write away from the old match.

### C2-R6-LIVE

- Longshot, French ACCC v1.11 §§18.1–18.2.2 p.189. Outside C4=C9=0,
  R6=C4 closes vertical display until frame restart, including in
  horizontal border or vertical adjustment. A restore cannot undo it.
- HARDWARE VERIFIED [C2-R6-LIVE] for the visible OUT cut. In Logon
  System's original Type 2 CPC SHAKER photos, scaling the step by
  caption spacing and local field width gives about 66, 63 and 65
  dots for `AP_00A5_F.webp`, `AP_00A6_G.webp` and `AP_00AE_K.webp`.
  This selects eight bytes (64 dots) over nine (72). The second raster
  of the middle field in `AP_009E_C.webp` gives about 144 dots, or
  18 bytes. See the private 2026-12-23 replay for scale and sensitivity.
- The private 2026-12-23 Type 2 replay runs the SHAKE27A OUT pairs at
  &4B3E and &4C59. MA and RA place the first writes at C0=4 on row 9
  rasters 0/1 and row 37 raster 0 in adjustment. The &4A6F write on
  009E is at C0=9, C4=0, C9=1. `crtc2-board-test`
  checks OUT and OUTI, a miss, a hit in horizontal border, adjustment,
  the restore and frame restart. The test leaves field selection alone.
- MODEL LIMIT [C2-R6-LIVE] compares stored R6 one clock after loading
  it, closing DE at +10 for OUT and +2 for deferred OUTI. Both precede
  the 40010's first byte sample at +44. The photos cannot locate the
  pin edge or establish OUTI timing. Measure CCLK, /WR, DE and RGB
  together. The R6=0 conflict at C4=C9=0 is separate (§18.3.2 p.191).

### C2-R6-ZERO-BYTES

- Longshot, French ACCC v1.11 §18.3.2 p.191. On the first raster,
  R6=0 alternates border and ink while horizontal display is open.
  The horizontal display condition qualifies the alternation. The
  text separately says that restoring a positive R6 on this raster
  cancels the border unless R6 was zero at C0=R1. It gives no
  earlier deadline for the restore. The DE sentence and the two
  BORDER steps on this page suggest opposite byte orders.
- HARDWARE VERIFIED [C2-R6-ZERO-BYTES] for the visible byte pattern.
  Logon System's original Type 2 CPC SHAKER photo `AP_009C_A2.webp`
  shows 40 isolated dashes in the middle stripe. `AP_009D_B.webp`
  has three groups of four gaps. Its two end runs measure about 9.2
  and 11.3 characters. The guest writes zero at C0=9, 17 and 25 and
  restores 8 four characters later each time. Border first predicts
  9 and 11.5 characters, ink first 9.5 and 11. The last odd byte is
  visible before R1. `AP_009F_D.webp` shows four gaps before the wide
  line ends. `AP_009E_C.webp` and `AP_00A4_E.webp` start the pulse
  loop on the next raster and leave the first stripe solid.
- The private 2026-12-23 replay enters SHAKE27A at &4832, including
  the countdown rollover for 009C. It checks both byte samples, MA,
  RA and unblanked RGB on both rasters. `crtc-type2-test` checks
  the address transfer and the terminal mask. `crtc2-board-test`
  covers OUT and OUTI before, across, at and after R1.
- MODEL LIMIT [C2-R6-ZERO-BYTES] uses the two CCLK edges for the
  DE waveform. The 40010 samples low then high and shifts equal
  eight-dot bytes. The photos do not resolve pin phase or OUTI.
  The model locks if stored R6 is zero at any point during C0=R1.
  With R1=40, writing zero at 44 and restoring 25 at 48 lets the
  next raster open. Locking throughout horizontal border instead
  suppresses that raster and changes 20 of 64 Fast trials. These
  timing distinctions have no direct hardware measurement.
- MODEL LIMIT [C2-R6-ZERO-BYTES] when R1 is missed and zero stays
  set. Page 191's missed-R1 example restores a positive R6. With
  R0=63, R1=64, R4=30 and R6=R9=0, the model enables 63 bytes on
  the first line and 127 on each of the next 30. Before the origin
  change all 31 lines were border. This possible regression needs
  a CPC measurement. The wide pin test does not assert next-row DE.
  A repeated odd IVM origin or C4 wrap uses the ordinary rule.
  V3 lacks write history and assumes no previous R1 hit before R1.
  Measure CCLK, /WR, DE and RGB across R1, after it and with zero
  held across the line end.

### C2-TERMINAL-BYTE

- Longshot, French ACCC v1.11 §17.6.2 p.188. If C0 reaches R0
  with horizontal display still open, the last byte is border. This
  includes R0=0. A missed R1 leaves the pending line address alone.
- HARDWARE VERIFIED [C2-TERMINAL-BYTE] for the visible seam. Logon
  System original CPC Type 2 SHAKER A2 `0009_C` shows the full yellow
  stripe at R1=63, `000A_D` a half stripe at 64. A3 `000D_B1` and
  `0013_E1`–`0016_F2` show the short-line seams. The E and F files
  repeat a photo pair. See the private 2026-12-23 Type 2 replay record.
- `crtc2-board-test` checks every DE and GA RGB clock across three
  lines at R0=0,1,3,63 with R1 equal and one higher. It also moves R1
  behind C0 while display is open. MODEL LIMIT [C2-TERMINAL-BYTE]
  puts the DE transition at the other CCLK edge (+44 of 64). The
  [40010](../ga40010.md) shifts two equal eight-dot bytes. The R1=R0
  controls locate the first output dot at +60 on this board model.
  Measure DE, CCLK and RGB together on a Type 2 to test the pin phase.

### C2-START-DEADLINE

- Longshot, French ACCC v1.11 §20.3.3 p.243 shows an OUT changing R12
  from #10 to #30 on the last raster. With R1=40 the next frame uses #30
  for C0=39 and 40, #10 for 41. The old R1 decides whether a transfer
  starts (§17.4.3 p.186). R1=0 has a separate AND-only frame reload.
- HARDWARE VERIFIED [C2-START-DEADLINE] for the reverse change only.
  Logon System's original CPC Type 2 SHAKER ACOPY photos
  `ACOPY_008A_A1.webp` and `ACOPY_008B_A2.webp` show the other bank
  below the caption at #28 and repeated text at #29. The caption specifies
  C4=R4=1, C9=7 and R1=#28. Chip markings and pin phases are unknown.
- SHAKE27A at &46B3 calls &4ABD with DE=#1000, then #3000.
  The production T80 caller replay checks the R12 OUT at &4AC3 and MA on
  the next raster for #27–#2A. See the 2026-12-23 private Type 2 replay
  record for inputs and setup. These are caption positions, independent
  of the SHAKER marker or the frame captured on MiSTer.
- `crtc2-board-test` checks both directions and both bytes at 39–41.
  `crtc-type2-test` covers moving R1, repeated transfers and zero.
  At R1=0, p.186 describes writes after C0=0. MODEL LIMIT
  [C2-START-DEADLINE] treats an R12 write within C0=0 after entry
  the same way. The pin test expects #1280 AND #3080 = #1080 at
  frame entry. Compare C0=0 and 2 on a CPC to settle the boundary.
  MODEL LIMIT [C2-START-DEADLINE] extends the rule to OUTI using the
  character containing its fifth microsecond. Repeat the sweep with OUTI
  and R13 on a CPC to check which side of the edge accepts a held write.

### C2-PIN-TIMING

- **Open:** The stock write window on an odd frame origin, and the timing of R0,
  R2 and R3 writes and of VSYNC within one character, need measurements on a
  CRTC 2.

### C2-REGISTER-READ

- **Rule:** R14 and R15 are readable (ACCC §21.2.2 p.245). There is no status
  register driver (§21.3.2 p.247).
- **Replayed by:** `crtc2-board-test`.
- **Open:** §28.1.9 p.293 omits R14 and R15. The readback follows the AmSpirit
  Lite 1.18.3 emulator. A read of both registers on an original machine would
  settle it.

### C2-ODD-ORIGIN-IVM

- **Rule:** Entering IVM on the first line of an odd frame repeats the origin
  with the current parity and line address (ACCC §19.6.3 p.218).
- **Replayed by:** `crtc-type2-test`.
- **Open:** The order on a stock machine when the write coincides with the C0
  rollover, or when R6=0, is not measured.

### C2-R2-JIT

- **Rule:** An `OUT (C),r8` that makes R2 equal to the current C0 starts HSYNC 4
  Pixel-M2 later than an early write (ACCC §14.7.1 pp.143-144,
  §9.3.4.1 p.54).
- **Replayed by:** `crtc2-mode-split-test`, `crtc-type2-test`. The fixture of
  `crtc2-board-test` gives the strobe phase.
- **Open:** The `OUT (C),r` strobe begins 9 of 64 clocks into the character.
  Seven more clocks place the pin 16 clocks (4 Pixel-M2) after the ordinary
  onset, which itself follows the character edge by one clock. Longshot
  reports optical blanking one Pixel-M2 earlier than Type 0 (§14.7.1
  p.143) and draws 33 dots for R3=2 (§14.9 p.146). The existing pin
  model and mode split test do not settle that optical difference.

### C2-R3-JIT

- Longshot, French ACCC v1.11 §§14.5.1, 14.5.4–14.5.4.2 pp.137,140–141.
  Lowering R3 to the active count by OUT releases HS four Pixel-M2
  after the ordinary fall. OUTI takes the ordinary edge. Zero encodes
  sixteen (§14.6 p.143). A missed match counts through wrap.
- HARDWARE VERIFIED [C2-R3-JIT] for the short band only. Logon System
  original CPC Type 2 SHAKER `AY_00C8_E.webp` shows a dark band about
  four characters wide ending in column #0E for R3=4, excluding the
  twenty-character result. The still cannot locate the pin edge.
- `crtc2-board-test` checks falls relative to VS and verifies the CPU
  strobes. `crtc-type2-test` moves R2 during HS, ends HS at R0 and
  checks the next VS. The short-line control keeps HS active on a
  simultaneous R2 restart (§§15.3.1–2 p.150). The private 2026-12-23
  replay runs SHAKE27A AY and SHAKE27B BI with their own R3 restores.
- MODEL LIMIT [C2-R3-JIT] uses pin phases +17 and +1 at 64 MHz for
  OUT and OUTI respectively. R2 priority on a live shrink is inferred.
  Probe CCLK, /WR, HS and GA blanking together. Also vary a second
  write after a miss and a held write extending a pulse at expiry.
  Neither case is decided by the AY or BI photographs.

### C2-VSYNC-MIDPOINT

- **HARDWARE VERIFIED [C2-VSYNC-MIDPOINT].** The original CPC Type 2
  [SHAKER CO/F photograph](https://shaker.logonsystem.eu/images/cpc/CPC/CO_CRTC2_F.webp)
  shows CPU-to-VSYNC words `7840 3C40 0050 7820 3C20 0060` twice, for
  offsets +0 and +1. With R4=77 and R7=0 the odd row reads `0050`
  and the even row reads `0060`. The photograph establishes the words.
  The test disk version and the electrical onset were not measured.
- **Replay, 27 December 2026.** On production T80, SHAKER 2.7 Module C,
  O, page F (02DA), writes R7=0 at C0=1 on both fields with R8=3 and
  R0=63. C4 is zero, C9 is zero on odd fields and one on even fields.
  The even-field polls see VSYNC low at C0=25 and high at C0=41.
  The photo cannot select a specific edge inside that window.
  Immediate VSYNC returned `0050` on both even rows. Waiting
  until C0=31 gives `0060` and leaves the other ten readings unchanged.
  For this replay a direct dispatch after initialization bypassed the
  menus and left the timing loop intact. The pin test `crtc-type2-test`
  replays the six distinct R7 writes and polls from C0=25 every 16
  characters. Both offsets give the same write positions, polls and
  expected words. It also checks row entry and hidden pulses separately.
- **MODEL LIMIT [C2-VSYNC-MIDPOINT].** Apply the even-field midpoint
  (ACCC FR §19.7.1–2 p.219) to a visible match before R0/2, whether
  created by row entry or by writing R7. Leaving interlace or losing
  the match cancels a reservation. Keep the immediate or hidden trigger
  of §16.4.3 p.171 for a write after the midpoint or during HSYNC.
  A pin trace on an original Type 2 sweeping the write across the
  midpoint and HSYNC would distinguish those cases and resolve ordering
  on the midpoint itself.

### C2-HSYNC-PIN

- **Rule:** With R3=2, the 40010 takes a mode change and emits a C-HSYNC of 1 to
  2 Pixel-M2 on CRTC 2 (ACCC §9.3.1 p.52). The change lands after display
  resumes on CRTC 0, 1 and 2 (§9.3.4.1 p.54).
- **Replayed by:** `crtc2-mode-split-test`.
- **Open:** The HSYNC pin must stay high past the CCLK sample of the Gate Array.
  One 64 MHz clock is the minimum. The output delay of the MC6845 is not
  measured.

## Classic Gate Array

### GA-MODE-LATCH

- **Rule:** The mode follows the requested bits while shaped HSYNC is high and
  is held when it falls.
- **Measured:** CPC 664 with a 40010 marked 37AA, R3=6, one source bit set at a
  time. D6 shows red, D4 blue, D2 green and D0 yellow, for both PRE and IN. A second
  CPC 664, whose Gate Array marking has not been read, gives the same colours as the
  first in SHAKER BI 01E5 with R3=3 and R3=6, 2026-12-22.
- **Replayed by:** `ga40010-test`, `classic-mode-boundary-test` (SHAKER BI 01E1
  and 01E5).
- **Source:** `local/captures/shaker-40010-onehot-disk-20261129`, and `IMG_5178` to
  `IMG_5185` in `local/captures/crtc-probe-disk-2/664/`. The contact
  trace of the 36AA die is in [the Gate Array notes](../ga40010.md).

### GA-PEN-DELAY

- **Rule:** CRTC 0 and 2 require the old mode on the first exposed dot
  (ACCC §9.3.4.3 p.58).
- **Measured:** The L36X probe on the 37AA. The Mode 2 to 0 band rejects using
  the mode of the shift controls for the pen masks. The Mode 1 to 2 bands
  reject a direct lookup from the latch, but would also pass with the mode of
  the shift controls. B40D on a CPC 664 (19 December 2026) shows the first dots of
  eleven ordinary and two shortened syncs, one source bit at a time. All 13 bands
  give the dot of the core.
- **Control:** On 24 December 2026 a second CPC 664 with CRTC 0 matched
  the 40010 model in all 13 B40P bands. Bands 05 and 08 light dot 36
  on this machine and dot 39 on the [464](#ga-early-serializer).
  The package marking on this 664 is unknown. See `IMG_5277` and
  `IMG_5278` in `local/captures/cpc-m4-20261224/`.
- **Replayed by:** `classic-mode-boundary-test` (L36X), `classic-ga-464-test` (B40D, B40P).
- **Open:** The die does not show propagation times, and no extra storage cell
  is established. The pen masks use the mode one dot after the shift controls,
  to align the FPGA pipeline. The upstream core drives the masks directly. The
  ink transients of the L36C, M, B and D probes are unresolved; see
  [the Gate Array notes](../ga40010.md).

### GA-EARLY-SERIALIZER

- **Rule:** The early part decodes a new mode one dot sooner than the 40010, for
  the shifter and the pen masks alike. It shifts ones into the byte.
- **Measured:** One CPC 464, board MC0002B, HD6845SP, 23 and 24 December 2026. B40,
  B40D, B40P and L36X, two photographs of each. All 53 bands after an ordinary
  sync agree, over the changes 2>0, 2>1, 2>3, 1>0, 0>2, 1>2 and 3>2 and unchanged
  Modes 2 and 3. The 40010 model misses 30 of them.
  - B40D 03 and 11, L36X 01 and 16: a bit that the 40010 still shows is gone.
  - L36X 04 and 05: the bits after the byte are ones.
  - B40P 03, 07 and 10: the new pen masks already apply on the first dot.
- **Replayed by:** `classic-ga-464-test`, with the 40010 of a CPC 664 as control on
  B40D. The photographs give lit against dark, and place a dot to about half a dot.
  A thread is one dot wide. In B40D, B40P and L36X at least one picture gives
  each thread at most 1.2 times the light of a steady one-dot Mode 2 band. The
  only thread of B40 repeats B40D 02. The L36X bars give 3.4 dots or more.
- **Source:** `IMG_5224` to `IMG_5232` in the `captures` folders of
  `local/probes/ga-464-20261223/`.
- **Divergence from the 40010 circuit:** Same mode latch and same LOAD. The SHIFT,
  KEEP and refresh decode takes the new mode one dot sooner. The next difference
  is the serial input of the shifter (U1101), which V03 ties to ground.
- **Open:** The part. The operator reports a 40007, but no photograph shows the
  marking, and nothing here separates a 40007 from a 40008. Read the last line of
  the package. No early part has been photographed with CRTC 1 or 2.
- **Differs from the ACCC:** The figures for the early parts (§9.3.4.3 pp.62-64)
  put the first visible bit of 0>2, 1>2 and 3>2 at another dot. The text of p.46,
  1/16 µs ahead when processing bits, agrees with the photographs.

### GA-EARLY-RELEASE

- **Rule:** On the measured 464, cutting a sync by writing R3 with
  `OUT (C),r` or `OUTI` keeps the picture black one dot longer than on
  the 664. An ordinary end or rewriting the same width gives the same
  first dot on both machines.
- **Measured:** The CPC 464 of [GA-EARLY-SERIALIZER](#ga-early-serializer), CRTC 0,
  R3 cut by `OUT (C),r` at C3=2. Dot 40 is dark in B40 09 to 13 and B40D 12, and
  dot 41 is lit in B40D 13. The 40010 of a CPC 664 lights dot 40 in B40D 12. After
  ordinary syncs both machines light dot 36.
- **OUTI, 24 December 2026:** On the same 464, bands 02 and 12 cut R3
  from 14 to 2 and lose dot 36. Band 04 still lights dot 37. Band 01
  ends normally and bands 03 and 11 write 2 over 2. All three light
  dot 36. On the second 664 of [GA-PEN-DELAY](#ga-pen-delay) all 13
  bands agree with the 40010 model, including dot 36 in 02 and 12.
  See `IMG_5270`, `IMG_5271` (464) and `IMG_5279`, `IMG_5280` (664)
  in `local/captures/cpc-m4-20261224/`.
- **GASTOCK, 24 December 2026:** On the same 464, `OUT (C),r` raising R3 from
  10 to 15 lights the first dot of the next byte about half, and the one after
  fully ([GA-BLANK-RELEASE](#ga-blank-release)). The model keeps the first dark.
  A cut from 14 to 2 leaves the same dot dark in B40D 12.
- **Replayed by:** `classic-ga-464-test`. `classic-mode-boundary-test` checks cuts
  at C3=0 and 1 on CRTC 0 and 1 against the published widths (ACCC §14.5.4.1
  p.141 and §14.5.4.3 p.142), which no photograph covers.
- **Model limit:** Early prevents a dot that loads a byte from ending the
  black. This exposes dot 36 one dot too soon on 464 OUTI bands 02 and
  12. The table shows what the current core produces
  with CRTC 0 and 1, in 64 MHz clocks from the character edge, four per
  dot. `classic-blank-release-test` runs every row but Fast on the production T80.
  `ga40010-test` writes R3 directly for +17, +26, +42 and +58.

  | End of the sync | Raw fall | White, 40010 | White, early | Early part known from |
  |---|---|---|---|---|
  | Ordinary | +1 CRTC 0, +5 CRTC 1 | +12, +16 | +12, +16 | photographs, CRTC 0 |
  | `OUTI` | +1 CRTC 0, +5 CRTC 1 | +12, +16 | +12, +16 | CRTC 0 photo differs by one dot, CRTC 1 unmeasured |
  | `OUT (C),r` | +17 | +28 | **+32** | photographs, CRTC 0 |
  | `INI` from BD03 | +26 | +44 | +44 | GASTOCK, CRTC 0: half lit at +44, full at +48 |
  | `IN A,(n)` from BDFF | +58 | +76 | +76 | model |
  | `OUT (C),r` in Fast mode | +42 | +60 | **+64** | model |

  The last three also carry the two dots of [GA-BLANK-RELEASE](#ga-blank-release).
  At +42 those end on a loading dot, hence the third. Fast is an option of the
  core, so no CPC can confirm that row.
- **Likely cause:** In the 40010 circuit, U1801 clears the colour flip-flops while
  raw HSYNC is high, so the picture returns on the first 16 MHz edge after it
  falls. If the early part releases them a little later, a cut timed by the CPU
  could miss an edge that an ordinary end still meets. The core puts both falls
  on the same quarter of a dot and cannot express that, so the byte position
  stands in for it.
- **Open:** Capture RGB, raw HSYNC, CCLK and 16 MHz on the 464 for
  OUTI bands 02 and 03. They run the same write with different initial
  widths. The core gives both the same raw fall. A trace would show
  whether the two falls straddle a sampling edge on the CPC. The
  colours of dot 40, and the pens just after a cut, are unmeasured.
- **Differs from the ACCC:** §14.5.4 p.140 makes every HSYNC one dot longer on a
  40007 or 40008. The figures on pp.141-142 show the extra dot after `OUT (C),r`
  and after `OUTI`. The photographs agree for both cuts and disagree for an
  ordinary end.

### GA-BLANK-RELEASE

**Measured on 24 December 2026.** GASTOCK cuts a long HSYNC by changing
R3. SHUT lets the Gate Array finish its own sync first. OPEN starts a
second sync before the cut. The following numbers give the first lit
step relative to the white guide in each band. All four machines light
the same step in SHUT and OPEN.

| Machine | INI SHUT | INI OPEN | OUT SHUT | OUT OPEN |
| --- | ---: | ---: | ---: | ---: |
| CPC 664, CRTC 0 | 10 | 10 | 6 | 6 |
| CPC 6128, CRTC 0 | 11 | 11 | 7 | 7 |
| CPC 6128, CRTC 1 | 11, variable | 11, variable | 7, variable | 7, variable |
| CPC 464, CRTC 0 | 11, half lit | 11, half lit | 7, half lit | 7, half lit |
| Core at 06f3b8e1, 40010, either CRTC | 9 | 11 | 7 | 7 |
| Core at 06f3b8e1, early, CRTC 0 | 9 | 11 | 8 | 8 |

Step 6 is the first step drawn. On the 664 the OUT release can therefore
be earlier. The Type 0 6128 had steady, fully lit first steps. Its dark
steps give at most 0.04 of step 12 in either red or green, and its lit
steps give 0.77 to 1.21. A rule based on CRTC type alone cannot explain
the difference from the 664.

On the Type 1 6128 the first steps shimmered between dark green and
red-brown, settling to red-brown after a few minutes. The initial
photograph IMG_5269 shows 0.20 to 0.55 of a full step in red and at most
0.06 in green. IMG_5299 shows more green. The colour varies at the same
step. On the 464 the first steps give 0.31 to 0.53 in red and green alike.
The next step is fully lit on both. The replay lets a partial step be lit
or dark and requires both bands to agree. The mode bars are white then
yellow on all four.

OPEN bands show a line inside the black. The photographs give 3.0 to
5.1 dots of width on the 664 and about 4 to 6 on the 464. The core shows
4 on Type 0. On the Type 0 6128, bands 2 and 4 put the centre at
−59.0 and −59.2 dots. Width estimates from the guide and integrated
light span about 1 to 5 dots. On the Type 1 6128 the line has about
0.3 dot of light in IMG_5269. IMG_5299 gives 0.13 in red and 0.17 to
0.26 in green. The core shows none on Type 1.

The Type 1 centre is at −58.8 in IMG_5269 and −60.5 and −60.3 in
IMG_5299. The replay requires a centre within 2 dots of all three
estimates. It allows 1 dot for the 664 and Type 0 6128 and 3 for
the 464. The 464 close-up puts the line at −56, the whole screen at
−59 to −61 and the core at −59.

**Replayed by** `classic-gastock-test` with the production T80, on the
40010 model for the 664 and both 6128s and on the early model for the 464.
The 464 is the HD6845SP machine of
[GA-EARLY-SERIALIZER](#ga-early-serializer), board MC0002B. All four
Gate Array markings are unconfirmed. On the 464, GASTOCK alone cannot
distinguish the two models. The half-lit step allows both 7 and 8. See
`IMG_5274` and `IMG_5276` (664), `IMG_5268` and `IMG_5269` plus `IMG_5298` to
`IMG_5301` (Type 1 6128), `IMG_5303` and `IMG_5304` (Type 0 6128), and
`IMG_5286` and `IMG_5287` (464) in `local/captures/cpc-m4-20261224/`.
The photographs constrain the return of light. They do not time the raw
HSYNC fall, explain the partial steps or test Fast.

The model keeps both blanking stages black when negative PHI accepts a
shaped HS fall. This can delay the first visible colour by two dots. The
CPC 664 SHAKER BI 01E0, 01E4 and 01E5 replays do not exercise this case.
On the 40010, removing that delay alone gives step 9 for both INI bands,
too early on every machine.

The first fresh LOAD after a snapshot is a core timing contract. Outside
blanking, colour reaches the pins three dots after LOAD in Mode 2 and
four dots after LOAD in the other modes. The restored mode still holds
when the Gate Array decides whether to release that first dot. Counting
64 MHz clocks from apply, the first fetch is at +44, LOAD at +52 and
the decision at +56.

CRTC reset drives raw HS low. The Gate Array then needs two character
edges with HS high to open shaped HS. V3 clears the divider even when
restoring inside HS, so the earliest rise is +128. V1 and V2 leave the
divider running, but [sna_apply](../../rtl/sna_apply.v) loads them on
the first character edge after reset. Even if that edge counts, the
earliest rise is +64. A legacy load into a running pulse could break
this timing. `sna-mem-drain-test` checks the first-edge requirement.

In the production T80 simulation (2026-12-23), both Fast `OUT` and stock
`INI` can cause a late fall. For the stock case use CRTC 0 or 1, solid
white Mode 0, R0=63, R1=40, R2=2 and R3=11. Write R2=13 at C0=3,
select R3 at C0=8 and write R3=10 at C0=13. At C0=17, `INI` reads
BD03h. The core also writes FFh to R3 on this read. Counting 64 MHz
clocks from the CCLK falling enable, raw and shaped HS fall at +26.
White returns at +44. Omitting the flush exposes white at +36.
Replacing `INI` with `IN A,(C)` gives a +17 fall and white at +28 either way.

French ACCC v1.11 §4.4.2 p.25 explains why a CPU read of a CRTC write
port sends data to the CRTC. It describes bus data for `IN A,(C)` and
the accumulator for `IN A,(n)`. At BD03h the PPI is absent.
Both the CPU and the CRTC see FFh in the motherboard model. GASTOCK writes 5A
and A5 to R15 and reads both back correctly. After each of 256
`INI` reads of BD03h with R15 selected, R15 reads FF on all four CPCs.
The screen shows the AND and OR of the readings, both FF.

`ga40010-test` checks the six colour pins after restore and uses direct
R3 writes to reproduce the +17, +26, +42 and +58 falls on both CRTC types
and both Gate Arrays. `classic-blank-release-test` runs the stock `INI` case,
and `IN A,(n)` at +58, on the production T80.
To separate CRTC timing from Gate Array timing, capture RGB, HS,
C-SYNC, CCLK, CPU PHI and 16 MHz together on marked 37AA and 36AA chips
to distinguish the two release times.

### GA-READ-BUS

- **Rule:** On the tested 6128 and 464 an I/O read that selects both the Gate Array
  and PPI port C lets the Gate Array take the byte driven by the PPI.
- **Measured:** GAIN on a CPC 6128 with CRTC 1 and a CPC 464 with CRTC 0 on
  24 December 2026. Both showed the same page. Neither Gate Array marking
  is confirmed. `IN A,(C)` at &76xx selects the Gate Array
  and PPI port C together. Rows C and D put the PPI pen number in port C,
  select the SEL pen, read, then send yellow without selecting a pen again.

  | Row | SEL | PPI |
  |---|---|---|
  | A: no read | yellow | blue |
  | B: read at &F6xx, Gate Array not selected | yellow | blue |
  | C: read at &76xx, port C = 3 | blue | yellow |
  | D: read at &76xx, port C = 8 | blue | yellow |
  | E: read at &76xx, no yellow sent | blue | blue |
  | KEY: &76 written on purpose, then yellow | green | yellow |
  | OTHER: unused pens | blue | blue |

  The CPU read `01 03 08`, the bytes in port C. C and D exclude a Gate Array that
  ignores the read. E excludes the byte &76, which T80 holds on its output during
  this instruction and which would turn the SEL pen green.
- **Replayed by:** `classic-ga-read-test`, the same program on the production T80.
  The 464 uses the early Gate Array model. Fast remains an inference.
- **Seen in:** Madness Demo reads port C at &760A, &7609 and &7608 while it plays
  music. While the core gave the Gate Array &76 there, it showed pens 10, 9 and 8
  of the Gozeur logo in green.
- **Source:** `IMG_5297` (6128) and `IMG_5306` (464) in `local/captures/cpc-m4-20261224/`.
- **Circuit:** The register select of [ga40010.sv](../../rtl/GA40010/ga40010.sv)
  has no RD term. Only the byte on its pins was wrong.
- **Open:** PPI port C is the only device measured. The core passes on any byte
  that the CPU would read, and an unanswered read gives FF, which selects no
  Gate Array register. The level of the undriven bus on a CPC is not measured.
  Type 4 boards keep FF in every case
  ([BOARD-TYPE4-GA-READ](#board-type4-ga-read)). GAIN on such a board would settle
  whether they follow this rule.
- **ACCC:** French §4.4.2 p.24 describes a Gate Array read as having no
  effect. Here the PPI also answers. The measurement establishes what the
  Gate Array takes from the bus, without implying it drives the bus.

## Classic board

### BOARD-IRQ-DELAY

- **Rule:** /INT reaches the Z80 a little after the Gate Array raises it
  (ACCC §27.7.2 pp.288-290).
- **Measured:** CPC 664, CRTC 0, program B25 V1, 2026-12-06. All 9 groups give
  the same values across 8 trials. HL=0 for NOP, HALT and RET, and HL=PC-4000
  for INC and ADD.

  | Group | Pad 0 | Pad 1 | Pad 2 |
  |---|---|---|---|
  | NOP | `0CE2` | | |
  | HALT | `0001` | | |
  | RET NC | `0672` | `0671` | |
  | INC HL | `0672` | `0671` | |
  | ADD HL,DE | `044C` | `044B` | `044B` |

  The raw Gate Array request falls 6 master clocks before the rising edge of T6
  of INC HL. /INT must therefore arrive after that edge (INC HL pad 0 reads
  `0672`) and less than 16 clocks later (ADD HL,DE pad 1 reads `044B`). The
  stock SHAKER DEC DE tables on CRTC 0 and CRTC 1 (02E3 reads `59`, 02E6 phase
  0 reads `0759`) give the same window.
- **Replayed by:** `classic-b25-test`.
- **Source:** `IMG_4401` and `IMG_4402` in
  `local/captures/hardware-session-2026-12-06/classic-b25/`. The disk is
  `classic-b25.dsk`, SHA `90111197...4db5`.
- **Open:** The acceptance window is 6 to 21 clocks on CRTC 0, and 2 to 17 on
  CRTC 1 from the Logon System photographs. The RTL uses 8 clocks (two Gate
  Array periods) for both. How the delay, below 250 ns, divides between the CRTC
  edge, the Gate Array and the Z80 setup time is not measured. A second CPC
  6128 with CRTC 1 (`IMG_4582.jpeg` and `IMG_4583.jpeg` in
  `local/captures/crtc1-ctm644-20261221/`) reads `044C` for ADD HL,DE pad 1,
  about 18 clocks. That is outside the 2 to 17 window and consistent with the
  variation between units in §27.7.2 p.290. No test asserts this single
  reading.

### BOARD-CRTC-WRITE-PHASE

- **Rule:** OUTI and OUTD update a CRTC register in their fifth microsecond, and
  `OUT (C),r8` in its third (ACCC §4.4.3 p.26, §4.4.4 Diagram B p.31).
- **Replayed by:** `crtc-t80-test`.
- **Open:** The ACCC gives the microsecond but not the instant within the
  character. A classic write that starts between nCLKEN and CLKEN is kept off
  ENABLE until the clock after CLKEN and is shown to the CRTC as held. The CRTC
  applies its own rules to it: R2 on types 0 and 1 (§14.7.1 p.143), and R0 and
  R5 on type 1 (§13.6.2 p.124, [C1-HELD-ROLLOVER](#c1-held-rollover)). OUTI,
  OUTD, OTIR, OTDR and `OUT (n),A` share this phase (§4.4.4 Diagrams A p.30 and
  B p.31). `OUT (C),r` is held only with no_wait.

### BOARD-CRTC-READ-BUS

- **Rule:** The CRTC cannot see RD. An I/O read at one of its two write ports
  stores the byte that the CPU reads. The CRTC itself does not drive the bus
  there, because A9 puts its R/W pin on write.
- **Measured:** CRTCIN on two CPC 6128s, one with CRTC 0 and one with CRTC 1,
  24 December 2026, one photograph each. The program puts 15 in R14 and 33 in
  R15, makes one access, then reads the selected register at &BFxx. All numbers
  are hexadecimal. Both machines give the same table. No bit changed in 64 passes.

  | Row | CPU got | Register |
  |---|---|---|
  | 1: select 14 | | 15 |
  | 2: select 15 | | 33 |
  | 3: 14 selected, `OUT` 0F to &B4 | | 33 |
  | 4: 14 selected, `IN` &F4, port A = 0F | 0F | 15 |
  | **5: 14 selected, `IN` &B4, port A = 0F** | 0F | **33** |
  | **6: 15 selected, `IN` &B4, port A = 0E** | 0E | **15** |
  | **7: as 5, `IN A,(n)`** | 0F | **33** |
  | 8: 15 selected, `IN` &F5 | 5E | 33 |
  | **9: 15 selected, `IN` &B5** | 5E | **5E** |
  | **10: as 9, `IN A,(n)`** | 5E | **5E** |
  | 11: 15 selected, `IN` &BD, no device answers | FF | FF |
  | 12: as 11, `IN A,(n)` | FF | FF |

  R12 reads 30 on the first machine and 00 on the second. Rows 5 to 7 select the
  register numbered by port A, so the CRTC took the PPI byte. It also left the
  bus alone: a CRTC 1 driving its status there would have cleared the low bits
  that the CPU got.
- **Replayed by:** `classic-crtc-read-test`, the same program on the production
  T80, with every line of the page compared. Port B reads F4 in that fixture, for
  reasons outside the CRTC: tape input, /EXP and brand links. Bit 6 is 1 and
  VSYNC 0 on both.
- **Source:** `IMG_5305` (CRTC 0) and `IMG_5302` (CRTC 1) in
  `local/captures/cpc-m4-20261224/`.
- **Differs from the ACCC:** French §4.4.2 p.25 says that `IN A,(C)` sends the
  byte on the bus, as measured, but that `IN A,(n)` sends A. Rows 7, 10 and 12
  put B4, B5 and BD in A, and the CRTC took the bus byte or FF.
- **Model limit:** An unanswered read gives FF in the core. Both machines agree,
  but other expansions could leave another level on the bus. CRTC 2 and Fast mode
  follow the same rule unmeasured. On a Type 4 board both the CRTC and the Gate
  Array keep taking FF. The discrete CRTC that runs unseen in Plus mode does too,
  so its cursor output to PlayCity is unchanged. CRTCIN on a CPC with CRTC 2 and
  on one with CRTC 4 would settle those two.

### BOARD-TYPE4-GA-READ

- **Rule:** On a type 4 board, an I/O read of the Gate Array port presents FF to
  it and keeps the selected ink.
- **Replayed by:** `crtc4-board-test`.
- **Open:** This follows the 40226 model of the AmSpirit emulator. The
  [6128 measurement](#ga-read-bus) covers a separate Gate Array. Run GAIN
  on a Type 4 machine to check whether its integrated part also takes the
  PPI byte.

## Floppy disc controller

### FDC-SECTORS

- **Rule:** READ DATA, READ DELETED DATA, WRITE DATA, WRITE DELETED DATA and
  READ TRACK share one sequence. The command's C, H, R and N advance with the
  sectors and are the ID in the result. At R = EOT, a multi-track command with
  an even H changes head once, with H+1 and R = 1. Otherwise the command ends
  with EN, because the CPC does not drive TC. A search ends at the second index
  pulse.
- **Basis:** Kevin Thacker's NEC765 exerciser for the CPC (2002). Its source
  records the expected result bytes and lists a real CPC+ among the development
  machines, but does not say which values were read from it. The NEC uPD765A data
  sheet settles the cases that the exerciser leaves out: a bad ID CRC and a
  missing data field.
- **Where they disagree:** The data sheet forbids MT and SK with READ TRACK and
  makes DTL the length for N = 0. The exerciser records a head change, skipped
  sectors and 80 bytes. The RTL follows the exerciser.
- **SCAN:** The three SCAN commands use the same sequence. The CPU sends the bytes
  and the FDC compares them with each sector. SH, SN, STP and the &FF mask follow the data
  sheet. The exerciser gives the result of a hit: no EN, and R is the sector that
  matched. The bench checks both.
- **SCAN, inferred:** Without a hit, EOT ends the command with EN and SN, as in the
  other commands without TC. The data sheet only gives SN. STP values other than 1
  and 2 count as 1. After an overrun, SH and SN describe the unfinished sector.
- **Overrun:** For DSK commands the CPU has 500 us for each byte. For HFE data the next byte sets the deadline (see [FDC-HFE](#fdc-hfe)). The data sheet
  gives 13 us in MFM, so a program that is a little late gets no error in the core.
- **Inferred:** When the motor stops during a command, the drive is no longer ready
  and the command ends with ST0 = 48, as it does when its disk is removed. The
  exerciser notes `48 00 00` for READ DATA, but does not check it. A real drive
  takes some time to drop READY. The RTL drops it at once.
- **Tested by:** `u765-test`, in `u765_command_test.cpp`. The exerciser cannot be
  redistributed, so the bench rebuilds its layouts.
- **Open:** We have not run the exerciser on an original machine. A run on a CPC
  with a second drive and a blank disk would settle the values. FORMAT TRACK
  ignores a clear MFM bit and writes a double-density track, because a DSK file
  cannot say that a track is single density.

### FDC-FORMAT

- **Rule:** FORMAT TRACK starts at an index pulse, takes four ID bytes per sector
  and ends at a later index pulse. It replaces the track's sector list and
  fills every sector with D. The model retains C from the previous command,
  returns the sector size in H (FDC-FORMAT-H), counts sectors in R and returns N.
- **Basis:** The uPD765A data sheet for the sequence. It gives the ID bytes of the
  result no meaning. The exerciser (`format1`, `format_nr`) that FDC-SECTORS
  describes uses N=2. FDCRES v2 varies the sector size.
- **Choice, not hardware:** MiSTer cannot enlarge a mounted image. A layout that
  does not fit in the track's block, or has more than the 29 sectors of its list,
  is refused with NW, as on a write-protected disk. An overrun during the IDs
  leaves the old layout, where a real drive has already erased part of the track.
- **Past the end of the image:** SEEK steps until PCN is NCN and knows nothing of the
  disk (uPD765A data sheet). The head then stands over a track without IDs, and
  FORMAT is refused there. Leaving it on the last cylinder would let a 42-track
  format overwrite that cylinder.
- **Tested by:** `u765-test`, the `format_` cases of `u765_command_test.cpp`. They
  build the expected image from the EDSK specification.
- **Open:** The controller asks for the IDs without waiting for each sector to come
  round. We know of no program that depends on that time.

### FDC-FORMAT-H

- **Rule:** On successful FORMAT TRACK with N=0 through 4 the fifth result
  byte (H) is the sector size in 128-byte units. The head in each written
  ID is the one supplied by the CPU.
- **Original machine:** CPC 6128, CRTC 1, drive A.
  [FDCRES v2 photograph](https://github.com/rgiot/bemu/blob/24899e5d2fe3a33a52f6c2c45104465c199898b6/tests/fixtures/claudestrad/photos/FDCRES/crtc1_resultat_fdcres_v2_crtc1_reel.avif)
  from the CLAUDESTRAD collection. FORMAT on cylinder 20 used N=2,1,3,4,0,2
  with 9,4,2,1,5,9 sectors. H was 04,02,08,10,01,04 hex. Each subsequent
  READ ID returned head 00.
- **Replay:** Run FDCRES from MESURES.DSK on a disposable copy. It erases
  track 20. The `u765_command_test` format cases check the result, image
  and sector access for all five measured sizes with independent layouts.
  The N=0 and N=3 cases use 29 and 4 sectors respectively.
- **Model limit:** Use the same eight-bit size field for other N and
  errors. The exerciser's `format_nr` also gives 04 when N=2 and the
  drive is not ready. On the first FORMAT the core returned C=01 on
  build 944. The photograph shows 14 hex after seeking to 14 and
  supplying IDs with C=14. Vary those two values independently of
  the previous command to identify its source.

### FDC-FORMAT-ID

- **Rule:** READ ID immediately after a successful FORMAT TRACK sees
  the first ID of the new track in all six FDCRES v2 layouts.
- **Original machine:** The CPC 6128 photograph in [FDC-FORMAT-H](#fdc-format-h)
  shows READ ID returning 00 00 00 14 00 C1 N after each FORMAT, with
  N = 2, 1, 3, 4, 0, 2. The photo does not show the previous layout.
- **Replay:** Run FDCRES as above. The `first_id_after_format` case in
  `u765_command_test.cpp` starts with nine sectors and replays the SEEK
  and six FORMAT and READ ID pairs through the CPU ports. It writes
  9, 4, 2, 1, 5 and 9 sectors in turn, starting each list at C1.
  Before the fix both this sequence and MiSTer build 949 returned C9
  on the first pair and C5 on the last. Reloading the sector list
  after index restored the old last position.
- **Model limit:** We infer that a reload after a seek or an address
  mark change should also preserve a sector advance that has already
  happened. This can change which ID the CPU sees next. The photograph
  covers only FORMAT. It does not establish how long a program can
  delay READ ID and still see the first ID, or the source of C in the
  FORMAT result.

### FDC-HFE

- **Model limit, 2 January 2027.** HFE v1 and v3 revision 0, IBM MFM, nominal
  250 kbit/s, one or two sides, up to 128 cylinders. V1 requires 250
  in the header. V3 accepts 200–300 as the double-density range because
  Greaseweazle derives this estimate from the first track. RATE opcodes
  set actual cell durations in 1/36 µs units. The stream starts at index.
  Each head has its own memory bank and skips trailing NOP padding.
  Weak cells use a free-running pseudo-random sequence. One table entry covers
  both heads. The offset counts 512-byte blocks. The length counts bytes
  before padding, split equally between heads. A cylinder must fit 32 KiB.
  The controller refuses writes and formats even on writable media.
- **Basis.** HxC's `hfe_format.h` and `hfe_writer.c` at `82e636a` describe
  the container. Greaseweazle `image/hfe.py` at `26690f899` gives an
  independent reader. Each block holds 256 bytes per head, earliest cell
  first in bit 0. At nominal speed, 16 cells make a 32 µs byte. The CPU
  can take it until the next byte arrives. This models the data stream,
  leaving the exact overrun threshold on a CPC open.
- **Inference.** A cylinder load starts at index. Beyond the last cylinder
  the head sees no fields and an index every 200 ms. A data mark must
  follow the ID CRC within 43 encoded bytes (688 cells). READ TRACK counts bytes
  from command N, including any CRC and gap inside that span. The first A1
  must have a missing clock. The second and third may have ordinary clocks.
  FatMag 1 uses 4489 4489 44A9 for IDs and 4489 44A9 44A9 for data.
  Its track 1 has three overlapping 2 KiB fields with identical IDs. The
  last crosses index. A strict triple of 4489 finds no IDs on this image.
- **Gap after data.** The [NEC µPD765A data sheet, GPL](https://hxc2001.com/download/datasheet/floppy/thirdparty/FDC/NEC/upd765A.pdf#page=10)
  specifies the time with VCO sync low after the two CRC bytes. For
  successive HFE fields we require the entire next sync to arrive after
  GPL × 16 cells. This lets the disk rotate through index during the gap.
  On a generated 6,250-byte track with ID syncs at byte offsets 50,
  2,123 and 4,202 each field spans 2,098 bytes including both CRCs.
  Reading the first field hides the second ID. The third field ends at
  the first ID on the next turn. READ TRACK takes fields 1, 3, 1 at
  GPL 0 and 1, 3, 2 at GPL 16. Moving the third ID 16 bytes earlier
  reproduces those two orders with GPL 12 and 20 respectively.
  CPCSyntaxError 0.30.0, instrumented at 66e8743, traced FatMag 1
  sending `42 00 01 00 00 04 03 10 05` via FB7E. In that peer, ignoring
  GPL repeats field 1 and stalls the loader. The RTL replay of that
  command matches all 6,144 bytes from the image in order 1, 3, 2.
  Measure the exact lock boundary on a CPC.
  DSK still uses the gap positions inferred from sector metadata.
- **Replays.** Run `make -C rtl/u765 test`. The generated tracks in
  `u765_hfe_test.cpp` check sector data, both heads and drives, interleaved
  seeks, CRC, deleted marks, a field crossing index, oversized READ TRACK,
  a weak region, rotation time, invalid spans, write protection and DSK
  replacement. A separate READ ID probe mounted `phX.hfe` (SHA-256
  `ed172645571a6e296d1a0941be45cd0c51116a8a00866fc1b9b62b353c704622`),
  settled drive A with motor on, waited 1,200,000 system clocks, then
  sent 4A 00. It returned 00 00 00 00 00 C6 02 in the v1 simulation.
  The first sector depends on phase.
- **IPF conversion.** The README command with Greaseweazle 26690f899
  and CAPSImage 5.1 produced HFE v3 with SHA-256
  `61b80bd65bb23387ba777be73fa71a79895a3122a3607d55a079aa9bb7b274c1`.
  Four generated tracks retained 100000, 100000, 102406 and 100000
  cells. Seven fixed payloads matched their checksums. Only bytes
  256–319 varied between reads of the weak sector. Greaseweazle omitted
  a final unformatted cylinder and reported up to 7.26 µs of timing error.
  No preserved title was used.
- **Status.** While READ ID searches, RQM stays low. The DSK model sets
  EXM and DIO at a simulated sync. HFE leaves them clear until results.
  The CPC timing of those bits remains unmeasured.
- **Open.** Measure the accepted A1 patterns, mark window, overrun boundary
  and phase after seek on an original CPC with known tracks. A successful
  image replay establishes file compatibility only.

### FDC-SEEK

- **Rule:** RECALIBRATE sets PCN to 0 and steps out until the drive is on track 0.
  It gives up after 77 steps, with ST0 = 70. A drive that is not ready ends SEEK and
  RECALIBRATE at once with ST0 = 68. SENSE INTERRUPT STATUS then returns the
  unchanged NCN after SEEK and 0 after RECALIBRATE. The main status register still
  shows CB 37 us after either command, and accepts the next command all the
  same. ST3 shows READY only while a disk turns.
- **Basis:** The exerciser that FDC-SECTORS describes (`recal_test`, `recal_test2`,
  `recal_nr`, `seek_nr`, `drive_status1`), and the uPD765A data sheet for the
  equipment check. The exerciser asks for busy 37 us after the command, counted from
  its instructions, and for the interrupt soon after. The RTL holds CB for 64 to 96 us.
- **Choice, not hardware:** PCN is also the position of the head. The head reaches
  track 0 when RECALIBRATE runs out of steps or finds the drive not ready, and a real
  one stays short of it. A second RECALIBRATE, which programs send for this reason,
  gives the same result on both.
- **Tested by:** `u765-test`, cases `recalibrate_steps`, `recalibrate_not_ready` and
  `drive_status`.
- **Open:** How long CB stays set on a real controller. A loop that reads the status
  register after a RECALIBRATE would show it.

### FDC-READY

- **Rule:** Between commands the controller polls the drives every 2.048 ms. A drive
  that becomes ready, or stops being ready, interrupts. SENSE INTERRUPT STATUS then
  returns ST0 = C0, with NR set if the drive is not ready. A later change replaces
  one that has not been read. These events do not show in the drive-busy bits of the
  main status.
- **Basis:** The uPD765A data sheet, which gives 1.024 ms at 8 MHz, and `sense_intr2`
  of the exerciser that FDC-SECTORS describes. It expects C0 just after the motor
  stops, also when the test before it has stopped the motor unread.
- **Inferred:** The end of a seek is not replaced. Any other command drops an event
  that waits, so a program that starts the motor and seeks finds the end of its seek
  first. The data sheet does not say what happens to the event. A real motor also
  takes time to reach READY and to lose it, and here both happen at once.
- **Tested by:** `u765-test`, cases `ready_interrupts`, `ready_interrupt_in_a_loop` and
  `ready_interrupt_before_a_command`.
- **Open:** On a real CPC, start the motor, wait a second, send SEEK, then read SENSE
  INTERRUPT STATUS until it returns 80. The list of results settles the inferred rule.

### FDC-ONE-HEAD

- **Rule:** The drive for a one-sided disk image has one head, so it ignores the
  side signal. A command for head 1 then finds the IDs of side 0.
- **Basis:** The built-in 3-inch drives have one head. No measurement covers it.
- **Tested by:** `u765-test`, cases `one_head_reads_side_0` and `one_head_mt`.
- **Open:** A READ ID with head 1 on a 6128 with its built-in drive would settle it.

## Filter and presentation

### VID-SHIFT-RGB

- **Rule:** A shaped sync one character wider moves the whole line on the
  monitor by eight Pixel-M2 (ACCC §14.4 pp.134-135). The horizontal blank moves
  with the picture.
- **Measured:** Original SHAKER D3, on a classic CPC and on a Plus. The blank is
  one byte late when the shift applies, and the raster follows.
- **Replayed by:** `classic-r3-position-test`, `asic-r3-position-test`.
- **Source:** `shaker-d3-late-paper-2026-11-27`.
- MODEL LIMIT [VID-SHIFT-RGB]: Full applies its ordinary byte delay to
  on-origin falls at ticks 16 through 22. A late R2.JIT rise at R3=4
  leaves only 15 ticks. It gets no delay and cannot invert the position
  of later lines. The separate extra byte still requires 16 ticks.
- **Replay (26 December 2026):** `full-phase-test` drives the Type 0
  R2.JIT pulse (rise four dots late, ACCC §14.9 p.146), then ordinary
  widths 5 and 6 without a reset. It checks the Full RGB ramp. In a
  production T80 replay on Types 0, 1 and 2, the CPU wrote R2=50 at
  C0=50 and restored R2=100 each line. After that loop at R3=4, the old
  filter placed ordinary R3=5 eight dots left of the same picture after
  a loop at R3=5. Loading the same R3=5 snapshot after R2.JIT at R3=4
  or ordinary R3=14 showed the same difference on frame two. Gate Array
  RGB was identical in both comparisons.
- **Open measurement:** Photograph a ruler on a CPC and CTM with
  ordinary R3=4 beside R2.JIT at R3=4, then hold R3=5 with ordinary
  R2. Compare the settled ruler with a run that skipped R2.JIT.
  The stock SHAKER D3 photographs do not cover this transition.
- **Open:** No photograph shows a line of the vertical border. The ACCC calls
  the displacement between widths five and six less precise than between four
  and five, so eight dots there is a choice and not a measured value. A width
  change switches at the classification, after the Gate Array has released the
  blank, so up to two dots at the band edge repeat or drop. Without HSYNC the
  select normally keeps its last value. After a long loss, the fallback sync of
  the filter can still classify and switch outside black, and a masked raw fall
  can hold the old select until the next admitted pulse. No hardware observation
  covers these rare cases, and they are left unhandled.

### VID-FULL-PHASE-PAIR

- **Rule:** With alternating complete HSYNC pulses of four and five characters,
  a stable pair shares a centre based on the pulse widths. An earlier rise adds
  eight dots on alternating intervals of 63 and 65 characters. Each pulse
  can extend by up to a quarter character (R3.JIT, ACCC §14.4 p.135).
- **Measured:** The original SHAKER D6 picture alternates in this way, and its
  text is coherent on a stock machine.
- **Tested by:** `full-phase-test` drives the filter and transport with raw
  HSYNC and checks the delay on a native-dot ramp.
- **Replay (23 December 2026):** With Type 0 rising at E+1 and cutting at E+17
  (E is CLKEN), production T80 running D6 0381 gives 272/336-clock pulses at steady
  spacing and with 65 characters into the shorter pulse and 63 into the
  longer one. Full delays RGB after SHIFT by four dots on the pair and
  twelve on the early line. D6 also holds each width steady. With a recent
  mix, the delays are eight dots for 272 clocks and zero for 336.
- **Scope:** Any repeating four/five pair can use the endpoint on either
  width and refresh the three-VSYNC history for later steady lines.
  A steady train alone cannot start it. Plus shares Full but its ASIC
  only changes HSYNC on character enables outside reset and restore,
  which clear qualification. All 4,588 complete Plus pulses in the archived
  D6 0381/0382 pin traces (27 November 2026) span whole characters.
- **Open:** The signed phase of each line is reconstructed from replays of the
  program, in a peer emulator and with the original program code.

### VID-EARLY-RELOCK

- **Rule:** The Full window follows a raw HSYNC that settles at an early
  position (ACCC §16.6 pp.174-176). It stays there while the pulses keep within
  8 ticks of that position, a tick being a quarter of a character.
- **Source:** `IMG_5281` to `IMG_5285` in `local/captures/madness-cpc-20261224/`,
  taken on 24 December 2026. They show the main part of Madness Demo (1994,
  128K), started with `RUN"MADNESS`, on an original CPC with a CTM. The run
  instructions ask for a 6128 with CRTC type 0. The photographs identify
  neither the CRTC nor the Gate Array.
- HARDWARE VERIFIED [VID-EARLY-RELOCK] for the visible layout only. In all five
  photographs no band has a black gap in mid-screen, and the top band shows a
  whole column of names at each side.
- **Program:** The first HSYNC inside each VSYNC is 23 characters away from the
  steady ones. In the names band, R2 writes make the line pulse one tick late.
  Both facts come from the simulated board with the production T80 and CRTC 0,
  not from a probe on a CPC. Six recordings of the raw pins, four inside the
  part and two that run into it, repeat the same 83,472-tick frame. Only the
  width of the fourth pulse varies (20, 21 or 84 ticks).
- **Replayed by:** `crt-filter-blank-test`. It plays that frame and checks the two
  facts from the photographs. When a one-tick move released the window, 228 of
  the 230 lines checked had the gap inside the picture. The bench also replays
  SHAKER B0 00CC, which leaves the raw line origin early after its retrace
  sequence. The window must let go when the pulses return by 16 ticks, stop, or
  move 12 ticks further away. In the last case the Full pulse in progress must
  still finish.
- MODEL LIMIT [VID-EARLY-RELOCK]: the way the window recovers its position, and
  the limit of 8 ticks, are display policy. Madness needs only one tick. Eight is
  the range the trained position already has. The tests only ask that the window
  stays for a pulse one tick late and lets go at 12 ticks early or 16 late.
- **Open:** A CTM follows a moved pulse gradually, while Full keeps one place
  within the limit, so the picture can sit up to two characters off. To settle
  the limit, photograph a ruler on a CTM while the line pulse moves by 1, 4, 8
  and 12 ticks each way in mid-picture, after an odd first pulse like the one in
  Madness. Nothing here was measured on a Plus.

### VID-WRAPPED-HSYNC

- **Rule:** One C3 wrap can last up to 31 characters. The ASIC emits the
  monitor C-HSYNC inside that long pulse (ACCC §14.5.3 p.139).
- **Replayed by:** `crt-filter-blank-test`, from SHAKER D6.
- **Open:** On a trained cadence the high time charged to the pulse mask is
  capped, so that SHAKER D6 admits the early next line. When a monitor accepts
  the next pulse is not measured.

### VID-DT-HOLDOVER

- **Rule:** The horizontal phase is kept through the start of VSYNC for the pair
  of stretched lines in SHAKER DT B1 and B2.
- **Replayed by:** `crt-filter-blank-test`.
- **Open:** The window is provisional. The handoff at +8 CE_4 comes from a replay
  of the production pins, checked against the settled picture of a peer
  emulator. Stock photographs do not resolve the edge.

### VID-SHORT-VSYNC

- **Rule:** SHAKER DT 02F0 on CRTC 0 produces pairs of complete one-line VSYNC
  pulses. The filter recognises the pair before it completes the output pulse.
- **Replayed by:** `crt-filter-blank-test`.
- **Open:** The late pulse passes the vertical age check but ends before the
  output line. The rejected early pulse then advances the stale count.
  Completing the accepted pulse on the vertical line clock is a display policy.

### VID-MASKED-BYTE-PHASE

- **Rule:** An established Full byte phase survives an early split sync that
  masks the real pulse at the trained line origin.
- **Replayed by:** `crt-filter-blank-test`, from SHAKER D3 with R3=5 and R3=4.
  Both keep the pulse at the origin and its width.
- **Open:** The recovery is a display policy and applies to the Full path only.
  No direct measurement is recorded for it.

### VID-LEADING-EDGE-HOLD

- **Rule:** When a long pulse still ends on the reference grid, the picture
  stays in place through a stable shift of its leading edge by one CE_4 tick.
- **Replayed by:** `crt-filter-blank-test`, from SHAKER BU 021B.
- **Open:** In SHAKER BU 021B the raw pulse gets shorter while the shaped sync of
  the Gate Array stays in place. Falls up to the nominal end of the Full pulse
  (count 24) follow the ordinary phase rule.

### VID-SHORT-HSYNC-MIDPOINT

- **Rule:** An early, stationary four-character pulse recovered in vertical blank
  gets the midpoint displacement of its C-HSYNC (ACCC §14.4 pp.134-135).
- **Replayed by:** `crt-filter-blank-test`, from SHAKER B0 00CF.
- **Open:** Limiting the rule to phases recovered in vertical blank is inferred.

### VID-PLUS-VBLANK-LEAD

- **Rule:** On the Plus the vertical blank starts one native dot ahead of its
  pixels, the same lead as the horizontal blank of the 40489.
- **Measured:** CPC 6128 Plus (40489).
  - Window-edge probe P2/4 to P4/4, 2026-12-09. A mid-frame vertical blank (a
    one-line VSYNC at C0=0 of line 112) blanks C0=62 dot 15, C0=63 dot 0 and
    C0=63 dot 1 on its first black line.
  - Open-items probe P1/6, 2026-12-08. The first 8 two-dot pixels of a 24-pixel
    code stay visible on the first black line, including the one on C0=62 dots
    14-15. The first black dot is therefore C0=62 dot 15.
- **Replayed by:** in `sim/plus`, `plus-window-probe` (P2 to P4),
  `plus-openitems-hardware` (P1) and `run/plus_vblank_release_tests`.
- **Source:** `IMG_4442.heic` to `IMG_4444.heic` in
  `local/captures/plus-window-20261209-hardware/`, and `IMG_4435.HEIC` in
  `local/captures/plus-openitems-20261208-hardware/`.
- MODEL LIMIT [VID-PLUS-VBLANK-LEAD]: when Full selects a
  [phase-corrected line](#vid-full-phase-pair), the blank still leads its
  RGB by one dot. For a total RGB delay of D dots including SHIFT, the
  tag comes from D−1 dots ago. This keeps the cut at 62.15 even when
  the whole line moves.
- **Replay (25 December 2026).** Production T80 ran variants of the P2
  cartridge. After the band R3 write, the guest issued 35 more writes of
  14h or 15h to BD03h, with 58 NOPs between successive LD A,n and OUT
  (C),A pairs. The last 32 HSYNC pulses before the extra VSYNC were
  spaced 64 characters apart. Widening the mark to 62.8 through 63.8
  exposed both signs of error. With phase RGB and the ordinary blank tag,
  11 of 17 dots stayed lit after alternating widths ending in four and
  only 3 after the reverse order. The steady controls each kept 7. The fast
  `make -C sim/plus full-phase-blank-test` drives those trains and marks
  at the display inputs. It checks for 7 lit dots in all four cases at
  VGA and the ASCAL input, with DE high and both mixed lines centred
  together between the controls.
- **Open:** The release edge uses the same lead as the onset. No photograph
  resolves the release dot. To check the inference on a 6128 Plus,
  photograph P2 with each alternation and separate marks at 62.14 and
  62.15. Only 62.14 should remain on the onset line.

## CTM644 monitor

The measurements describe movement of the image on a CTM644, in Mode 2
dots, positive to the right. The horizontal receiver estimates that motion
from Gate Array sync. Its coefficients do not identify the circuitry inside
the monitor. The public tests in `sim/crt_response_test.cpp` drive pulse
schedules at the receiver inputs. They do not run the original disks. Only
the schedule of PAIR page 06 is checked against its program.
Unless otherwise stated, the source was the [CPC 6128 with CRTC 1 used
from 21 December](#machine-identification).

### VID-CTM-TRACK

- **MODEL LIMIT, 2 January 2027.** The experimental receiver now gives
  equal weight to two sets of CPC photographs. The earlier calibration
  targeted the December CTM644 alone. No measurement establishes which
  setup is more typical, the position of either horizontal hold control,
  or whether the published pages all used one monitor.
- **Two physical references.** Match the 44 [Shakerland CRTC 1 D3 pages](https://shaker.logonsystem.eu/tests?crtc=1&test=D3&cpc_CPC=1)
  (0314–033F) to the corresponding unmodified SHAKER 2.6 pages by R2 and
  R3. On A5 (R2=2E/0B, R3=06) the published picture settles about 19
  Mode 2 dots left. The December picture keeps moving and reaches about
  72 dots left after 64 lines. The new fit reaches 44 left, the old one
  79. On C6 both settle to the left. The new fit reproduces that lock.
- **How we chose the constants.** Measure displacement from the static
  paper edge, positive rightwards, scaling the paper to 640 dots.
  Use the right edge in columns 1–7 and the left in 8–11 to avoid blanking.
  Remove screen curvature using undisturbed rows. For D1–D6 the return
  can still be moving, so use curvature from locked pages in the same set
  and register at the top. Locate the blank rasters between the printed
  digit rows in each photo. A quadratic fit to these lines corrects a
  relative offset of about six lines that scaling by paper height alone
  introduced. Camera tilt can still shift the edge one to three lines
  relative to the digits. Allow several dots of optical uncertainty.
  Fit by squared error to the mean of each pair on each of 64 band
  lines and 40 return lines, with equal weight per page. Vary free-running
  bias and antiphase together and recenter ordinary lock with REST.
  The two best phase settings differ by less than 0.01 dot RMS. We
  chose 97 clocks for the closer A5 endpoint and slightly lower pooled
  absolute error. The receiver never detects a page or program.
- **Results and trade-offs.** Over those 44 trajectories, RMS error to
  the midpoint fell from 12.35 to 5.08 dots. Mean absolute error fell
  from 12.81 to 6.58 against Shakerland and rose from 3.60 to 6.38 against
  December. On the other 72 December ramps, mean absolute peak error rose
  from 3.37 to 20.62 dots. D4 A is a separate miss where the photographs
  agree. The plateau is +16 dots against +12.15 and +12.30, and the dip
  is −6 against about −8. The bench reports and bounds this miss. See
  [missing HS](#vid-ctm-gap) and [weak pulses](#vid-ctm-weak) below.
- **Reproducing the reference.** The default REST / BIAS / ANTIPHASE
  values are 268 half clocks, 156 Q8 dots and 97 clocks. Set the
  `crt_response` parameter `DECEMBER_CTM=1` at elaboration to restore
  274 / 234 / 84. Both test targets build both versions. There is no
  runtime switch. The December measurement tables and limits are unchanged.

- **Measured on 21 December 2026.** SHAKER 2.6 D3 sweeps the positions of
  two pulses of equal width over 204 pages (IMG_4610–4813). The picture
  ramps or locks to one side. D4 and D4CTRL (IMG_4597–4598) show a dip of
  about eight dots, a plateau near +12 and a brief exit spike near +18.
  Full SHIFT P1 (IMG_4594–4596) moves +6.2, +8.1 and −14.9 dots when R3
  steps from 6 to 5 to 4 and back to 6.
- **Measured on 23 December 2026.** PAIR.DSK 01–07 on the same 6128
  (IMG_5216–5222) changes the pulses on a band of lines. The table gives the
  R3 values that the program sets. Rates and peaks are read from the
  photographs, in dots, over the band.

  | Page | R3 before and after | Primary in the band | Extra in the band | Band lines | Rate per line | Peak |
  |---|---|---|---|---|---|---|
  | 02 | 3 | 3 | 3 | 64 | −1.1 | −67 |
  | 03 | 3 | none | none | 64 | −1.1 | −67 |
  | 04 | 3 | none | 3 | 16 | −2.4 | −38 |
  | 05 | 3 | 3 | 4 | 16 | −3.7 | −59 |
  | 06 | 3 | 3 | 3 and 3 | 64 | −2.3 | −140 |
  | 07 | 6 | none | 6 | 16 | −8 | −118 |

  An equal narrow pair (02) drifts like missing sync (03). Its extra alone
  (04) drifts faster, and so does a pair with a wider extra (05). Page 07
  follows wide primaries where 04 follows narrow ones, so the two differ in
  the preceding pulses as well as in the extra, and their difference cannot
  be put down to the extra's width alone. Pages 02–06 return slowly and
  speed up. Page 07 returns at about five dots per line. Positions come from
  registering the printed raster code. They are good to about one line, and
  to 1.5 dots at paper line 144 or 1–8 dots at 228.
- **Measured on published photographs.** SHAKER 2.6 D7 (0383–0387) moves R2
  between two values on alternate lines of a 100-line band. The
  [SHAKER](https://shaker.logonsystem.eu/) photographs show an original CPC
  with CRTC 0 and its colour monitor, a different specimen from the one
  below. Once settled, the text and checkerboard of the band look sharp
  on all five pages. The left paper edge relative to the paper above and
  below gave +7.2 dots on A4 and −8.5 on A5. The band's rows on A1–A3
  gave no reliable edge. The D6 half-character scroll (0381, 0382)
  alternates R3=5 and 4 as well. Its text is sharp in the one scroll
  position that was photographed.
- **Measured on 25 December 2026.** SHAKER 2.6 on a CPC 6128 identified
  on screen as CRTC 0, with a CTM644. JPEGs 5355–5366 are in
  `local/captures/shaker-ctm-6128-t0-20261225/previews/`. D7 A1–A5
  (0383–0387, 5357–5361) show hex digits and B1–B5 (0388–038C, 5362–5366)
  show bars. Both end in a checkerboard. Matching R2 captions do not
  establish write order. The last two columns are comparisons for A only.

  | D7 | R2 pair | Frame R2 | Checker A | Checker B | White exit A / B | MiSTer 902 | Receiver bench |
  |---|---|---|---:|---:|---:|---:|---:|
  | 1 | 2E/2F | 2E | −6.4 | −5.3 | −6.1 / −6.5 | −7 | −8 |
  | 2 | 2E/30 | 2E | −13.7 | −13.5 | −14.3 / −14.5 | −15 | −16 |
  | 3 | 2E/30 | 2F | +1.6 | +1.9 | +1.4 / +1.7 | +1 | 0 |
  | 4 | 2E/31 | 30 | +3.3 | +3.5 | +3.6 / +3.3 | +2 | +1 |
  | 5 | 2E/32 | 30 | −12.4 | −12.4 | −12.8 / −12.0 | −14 | −15 |

  Each page has its own reference. The optical position averages the two
  paper edges in the settled checker (roughly paper rows 138–160), relative
  to a quadratic fitted above and below the band on each side. The eight-dot
  checker repeat gives the local scale. White paper either side of the
  return gives an independent check on the step. Allow about **±2 dots**
  for absolute placement from the spread between sides and methods. The
  decimals distinguish estimates. A single edge can be further out.

  A smaller displacement alternates inside the paper. After accounting for
  programmed checker flips and the repeated rows at eight-line joins, the
  swing near the left, centre and right is about 0.3/0.5/0.7 dots peak to
  peak on pair 1, 0.5/0.9/1.3–1.4 on 2–3 and 0.6/1.0–1.1/1.5 on 4–5.
  The red bars confirm the increase across the screen, with slightly
  smaller amplitudes. The outer rim is separate. The photographs do not
  identify which sync tip goes with which row. In the earlier red bar
  strip, the centre also drifts about 2½ dots left on B5, against less
  than 0.3 dot on B1–B4.

  D6 0381 (Mode 1, 5355) and 0382 (Mode 0, 5356) show coherent letters.
  In four-character samples on the complete upper lines, odd ink rows
  lie within half a dot of the mean of their neighbours. Whole letters drift
  about two and four dots left respectively down the image relative to
  the white field, with about a dot of geometric uncertainty. These
  stills establish neither the scroll phase nor motion between fields.
- **MiSTer check, 25 December 2026.** Build 902 (`6624cc76`, Type 0,
  CRT response) gave the D7 offsets above at the first non-border pixel
  on PNG rows 178–203 relative to row 90. Rows 212–218 agree. A5 moves
  from −12 to −15 between rows 138 and 150 while A1–A4 hold steady.
  This resembles the slower B5 entry, though the patterns differ. On
  D6 Mode 1, all five sampled stem rows stayed at 196 in each of nine
  samples where the earlier build alternated between 197 and 195.
  There is no matching Mode 0 board capture here.
- **Simulated, not measured.** The pulse widths and positions come from
  replaying the disk on this core: 256, 197, 133 and 69 clocks for R3=6, 5, 4
  and 3. No oscilloscope trace of the Gate Array output exists.
  `classic-pair06-pulses-test` runs the loop of page 06 on the board and
  compares every pulse with those the receiver test drives. The match
  matters: 70 clocks instead of 69 move the settled picture of page 06 by
  about 50 dots RMS.
- **Fitted rule.** Each tip pulls the line. The phase detector has a stable
  zero at lock, where the pull is back toward it, and an unstable one 97
  clocks before half a line (84 for December), where the pull is away from it. The pull is
  linear in the distance from that zero, up to a limit proportional to the
  tip's width above 18 clocks. Pulls add, and a constant bias gives the
  free-run drift. The line follows the mean of the last two windows. This
  cancels the alternating component of the pull and starts the return
  gently, as on D8 and HOLD. For the December fit the first step of the D8 return
  is 0.3 dots off, against 2.6 without the mean. In this rule the pair of page
  02 drifts freely because its two pulls cancel. The photographs show the
  equal rates, not the cancellation.
- **Tested by** `crt-response-test` and `crt-response-d3-sweep`.
  For the default, `ctm644_d3_photos` compares 13 eight-line means per
  page in `crt_response_photos.h` to reduce sensitivity to registration
  of the bends. The binned midpoint RMS is 4.86 dots (limit 6), with mean
  absolute errors of 6.46 and 6.22 dots (limit 7.5 each). The sweep checks
  all 204 December lock/drift classes on fields one and three.
  `ctm644_alternating_sync` drives pulse patterns from the core's D6
  and D7 replay. It checks registration and recovery and allows one dot
  between adjacent settled lines. D6 covers equal and split R2 with R3
  alternating between 5 and 4. Neither train identifies the photographed
  phase. For D7 the bench averages the displayed RGB ramp displacement
  over 60 settled lines relative to the undisturbed ramp. For the December fit this sits
  one dot left of the rendered MiSTer edge on all five A pages. The
  regression ceiling against each A checker is **3 dots**, allowing the
  two dots of optical uncertainty and that observed one-dot difference.
  No offset is applied. B and the white exit corroborate the placement.
  The published specimen retains its separate 8-dot limits against the
  original +7 and −8 targets for A4 and A5.
  The paired fit bounds the known errors on PAIR 02–05 and
  keeps the amplitude checks on 06–07. For the December calibration,
  `ctm644_pairs` replays `crt_response_pair.h` within 6 dots RMS, except page
  06. `ctm644_pair06_settled` scores page 06 at field 32, once its picture
  repeats, and records a known miss. The December sweep checks fields one
  and three against `crt_response_d3.h`. It matches 203 of 204 regimes. Mean
  absolute peak errors at R3=6, 5, 4 and 3 are 4.6, 3.9, 1.0 and 6.2 dots. A
  fixed 256-clock primary checks stability only.
- **MiSTer check, 24 December 2026.** With the previous fit, on 2840a68d with
  CRT response, Type 1 and original CPU timing, PAIR 02 and 03 peaked 67 and
  66 dots left of the page 01 ruler. Pages 04 and 05 peaked 41 and 56 dots
  left. Page 07 reached the 112-dot limit relative to its wide-pulse baseline.
  On 06 the upper ruler moved 42 dots between its extremes on paper lines
  22–77. The CTM644 photograph shows a steady upper ruler.
- **Open.** The slopes, limits, antiphase point and loop filter are fitted.
  - D7 A4–A5 spacing is about 16 dots in both sets of photographs and on
    MiSTer. The common shift differs. The 25 December controls A1–A3 also
    lie slightly right of the MiSTer edge. They give no reason to move
    A4 and A5 alone by five or six dots to fit the published left edge.
    Extending the model's linear range from about 20 dots to 25 to fit
    that edge also makes D8 return too fast. The specimen, setup and
    choice of edge remain confounded. A single whole-dot shift per line
    cannot reproduce the small swing that varies across the paper.
    Repeat with a fixed camera, both edges, steady paper
    at R2=30 and the wide pairs in both orders. Capture C-SYNC and an RGB
    edge together to identify electrical phase. A burst across D6 scroll
    phases would test whether the strokes stay together throughout.
  - On PAIR 06 the paired fit restores the steady upper ruler but still
    scores 8.22 dots RMS. The December fit does not come to rest between
    bands. Relative to each picture’s own upper ruler, that fit is 13.3 dots RMS away over paper lines
    22–214 at field 32, but its upper ruler moves 46 dots where the
    photograph's stays within 0.3. The score is sensitive: a tip-width offset
    of 19 clocks instead of 18 gives 57 dots. The test fails above 15 dots and
    accepts any better picture. The previous fit scored 63.6 dots, and a
    captured MiSTer frame matched it on all 216 lines. The second extra may
    pull less on the CTM644. A sweep of one extra's position without a primary
    would show whether position or order weakens it.
  - In the December fit the ramp ends too sharply near antiphase. R2=0B and 0C at R3=3 are 11
    and 29 dots off, and 0C at R3=4 ramps where the monitor locks.
  - In that fit R3=5 and 4 return up to six lines early, and the D4 exit undershoot of
    one dot stays below half a dot.
  - Antiphase follows half the learned period on other line lengths. No
    measurement covers one. The two-window collector accepts periods of
    641–16383 clocks to bound overlapping pulses and signed ages.

### VID-CTM-GAP

- **Comparison, 1 January 2027.** At the end of the 64 missing lines on
  [D8 A6, CRTC 1](https://shaker.logonsystem.eu/tests?crtc=1&test=D8&cpc_CPC=1)
  the published CPC ruler has moved about 14 dots left, against 64 on
  the December setup. This measures relative drift of the source and
  receiver together. The photographs do not establish either monitor's
  horizontal hold setting or whether the same setup produced D3 and D8.
- **Measured on 21 December 2026.** SHAKER D8 (IMG_4599–4604) removes HS
  for six intervals from 8 through 64 lines. The ruler moves left by 0.88
  dots per missing line over 8 lines and 1.0 over 64, then returns.
- **Tested by** `ctm644_missing_hsync` using `crt_response_d8.h` and
  `ctm644_vs_hold`. A window masked by VS cannot establish missing HS.
  For gaps of 8, 16, 24, 32, 48 and 64 lines the published right edge
  moves −2.3, −4.4, −6.7, −8.6, −11.1 and −12.6 dots. The last estimate
  differs from the central ruler above by about 1.4 dots. Against the
  midpoint of these edges and the December ruler, the default scores
  1.68 dots mean absolute error over fields one and three, down from
  about 12. These gaps did not enter the D3 objective. Both builds must
  drift monotonically and relock. The December build also checks all 84
  readable samples of the return per field.
- **Open.** The December fit follows the ruler at gap end within 2 dots. The faster drift of
  long gaps comes from the loop filter, whose constants are fitted.

### VID-CTM-WEAK

- **Measured on 21 December 2026.** PULSE.DSK 01–07 (IMG_4851–4857).
  A 69-clock extra beside a primary of 133–256 clocks moves the ruler by
  about a dot or less. Page 04 holds −14.6 dots for 64 lines. On 07 eight
  256-clock extras beside a 69-clock primary move it about 65 dots left.
- **Measured on 22 December.** FOLLOWUP.DSK HOLD 12–15 on the 6128 and
  CPC 664 (IMG_5101–5102 and 5116–5120). Page 14 holds −14 to −15 dots
  for 140 lines. Narrowing a lone primary from 197 clocks to 69 on page
  15 gives initial drift and then a slower move to −87 dots at line 138.
  COAST.DSK 01–04 on the 6128 (IMG_5152–5158) extends the eight extras to
  nine, ten and twelve. At paper line 144 the additional displacement is
  about −10, −20 and −40 dots. All four settled pages return right by 208.
- **Tested by** `ctm644_pulse_selection`, `ctm644_hold` and `ctm644_coast`
  with the sampled curves in `crt_response_pulse.h` and `crt_response_hold.h`.
  Only the December setup has these measurements. Its calibration retains
  all original limits. On PULSE 05/07, HOLD 15 and COAST the default checks
  movement and recovery. HOLD 15 reverses early and RMS error rises from
  0.73 to 30.43 dots. COAST still moves right on every page. Shorter bursts
  now reach centre earlier, changing the ordering of the distance travelled
  between lines 144 and 208. On COAST 04 the return is +59 dots against
  +31 to +36. The default allows at most 28 dots outside the measured
  interval on any page.
- **Open.** The separator time constant and the peak's attack and release are
  fitted. PULSE 07 and
  settled COAST 01 give the same pulses but different absolute positions at
  line 208. Repeat both with one camera position and a common reference.
  The launch image (IMG_5151) lacks an undisturbed upper reference.

### VID-CTM-VERTICAL

The 350-line fallback with rows 55–325 visible follows AmSpirit Lite 1.18.3
on B4 019A. The watchdog, acceptance threshold for short shaped VS pulses
and first synthetic line are display policy. The `crt-vertical-test` bench
checks the receiver pins during loss and return of sync. The
`b6-response-handoff` bench checks profile switches at the motherboard
and native VGA pins. Measure acquisition and the return to ordinary sync
on a CTM644 before attributing them to hardware.

## Plus paths in the shared board

### ASIC-BOARD-IACK-SPLIT

- **Rule:** IC116 shapes IORQ from READY when A13=0. An interrupt acknowledge can
  then lose IORQ before the ASIC drives its vector.
- **Measured:** CPC 6128 Plus, program PA8-B page 2, 2026-12-05. PRI=FF is
  pending under DI, with IVR=0 and I=&B8. The sequence `EI; LD A,&97;
  LD (&B803),A` from Sonic, acknowledged at &9831 (A13=0), takes the empty
  vector 04 at each of five 1 us steps across L255/C63 to L256/C0. At &A831
  (A13=1) it takes the raster vector 06. An `LD (DE),A` control splits at A13=0.
  A13=1, HALT and NOP take 06. DCSR reads 80 in every handler. Each row has
  eight identical repetitions.
- **Replayed by:** `pa8-dma-aperture` in `sim/plus`.
- **Source:** `IMG_4390` in
  `local/captures/pa8-dma-aperture-probe/hardware-6128plus-2026-12-05/`. The
  gates are on the
  [CPC Plus CPU schematic](https://oldwiki.cpcwiki.eu/imgs/8/84/CPC_Plus_CPU_Schematic.jpg):
  IC116 G3, G2 and G1, D201, D202 and R210.

### ASIC-BOARD-READ-HOLD

- **Rule:** The last PPI or CRTC response stays on the bus across IC116 gaps
  within one raw IN.
- **Measured:** CPC 6128 Plus, program D6READ V1, 2026-12-19. All 112 reads of D6
  (PPI port C) and 9F (CRTC R15) per run return the written byte. DF and FF
  return 78, 50, 00, A5 and A2 for ED78, ED50, DB00, DBA5 and EDA2.
- **Replayed by:** `d6read-hardware` in `sim/plus`.
- **Source:** `IMG_4514` and `IMG_4541` in
  `local/captures/hardware-session-2026-12-19/6128-plus/phone/`.
- **Open:** The photographs cannot separate continued drive from charge
  retention.

### ASIC-BOARD-IO-OPEN-READ

- **Rule:** An I/O read that no device serves returns the last memory byte,
  including immediate operands.
- **Measured:** CPC 6128 Plus, program PA1 V4 screen 26, 2026-09-28. Gate Array
  reads return 78, 40, 50, 58, 60 and 68.
- **Replayed by:** `d5-asic-audit` in `sim/plus`.
- **Source:** `IMG_3968`.

### ASIC-BOARD-PAGE-OPEN-READ

- **Rule:** An undriven read of the ASIC register page returns the last byte read
  from memory.
- **Measured:** CPC 6128 Plus, program PA4 V4 screen 29, 2026-09-28.
  `LD A,(5000)` returns 50, `LD A,(6800)` returns 68 and `LD A,(HL)` returns 7E.
- **Replayed by:** `d5-asic-audit` in `sim/plus`.
- **Source:** `IMG_3971`.

### ASIC-BOARD-VBLANK-RELEASE

- **Rule:** Colour returns right after the 26th Gate Array HSYNC fall that ends
  the vertical blank (ACCC §16.2.3 p.167).
- **Measured:** CPC 6128 Plus.
  - Plus probe batch P1/9, 2026-12-07. Band 1 replays the SHAKER 02EF burst of 29
    HSYNC pulses of 2 us. All three short green dashes after the 26th fall are
    visible. This rules out a hold for short intervals, which the AmSpirit
    emulator suggested, and a uniform release lag of 16 dots.
  - Open-items probe P1/6, 2026-12-08. The same tag sets the onset in Full. The
    band is 26 lines tall although VSYNC lasts one line. The onset dot is under
    [VID-PLUS-VBLANK-LEAD](#vid-plus-vblank-lead).
- **Replayed by:** in `sim/plus`, `run/plus_vblank_release_tests`,
  `plus-openitems-hardware` (P1) and `plus-window-probe` (P2 to P4).
- **Source:** `IMG_4417.HEIC` in
  `local/captures/plus-probe-20261207-hardware/`, and `IMG_4435.HEIC` in
  `local/captures/plus-openitems-20261208-hardware/`.

## RAM expansion

### RAM-CARD

- **Model limit.** The CPC 464, 664 and both Plus computers use the 6128
  C0–C7 mappings with banked RAM fitted. A 64 KB bank ignores D5–D3 and
  A8. A 512 KB card uses D5–D3, and a 1 MB card also uses A8 (low for
  the second half). Ignoring unused bits makes out-of-range pages alias.
- **Basis.** The [CPC RAM expansion design notes](https://github.com/revaldinho/cpc_ram_expansion/wiki)
  describe the 512 KB card replacing the second 64 KB of a 6128, the
  &7Fxx and &7Exx ports on a 1 MB card and how dk'tronics cards provided
  6128 banking on a 464 or 664. The core assumes the same mappings across
  cards. We have no measurement of out-of-range selections.
- **Software comparison, 31 December 2026.** CPCSyntaxError v0.30.0
  (`setRamConfig`) and CPCEC (`gate_ram` and `ram_extra`) also fold
  missing pages onto fitted RAM up to 576 KB. For example, on a stock
  6128, &CC and &C4 at port &7F00 both select the first banked block.
  With 1 MB fitted they disagree about ports below &7Exx. We follow
  CPCEC in using only A8 to select the half.
- **Tested by** `sna-mem-drain-test` at the motherboard RAM address pins.
  To check a particular card, write distinct markers to each page via C2
  on both ports, then read them back through C4–C7 and check C0–C3
  against the same markers and untouched base RAM.
