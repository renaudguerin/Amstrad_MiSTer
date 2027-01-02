# Plus and GX4000 evidence

See the [marker format and sources](README.md).

"Page 2 of 9" means the second screen of a nine-screen probe cartridge. The
probe programs named below are built from `scripts/diagnostics/`:

| Name used below | Source |
| --- | --- |
| Hardware probes (V3 and V4 screens, numbered probes) | `plus_hw_probes.asm`, `plus_hw_probes.py` |
| Probe Batch (9 pages) | `plus_batch_probe.py` |
| Follow-up Probe (3 pages) | `plus_followup_probe.py` |
| Open-items Probe (6 pages) | `plus_openitems_probe.py` |
| Window-edge Probe (4 pages) | `plus_window_probe.py` |
| WALK, P4.CPR, P4TAG.CPR, P6.CPR | `plus_session_probe.py` |
| P1V3, P1R96, P1SWEEP | `plus_status2_probe.asm` |
| PA7, PA8, PA9, PA10 | `pa7_dma_overlap.py`, `pa8_dma_aperture.py`, `pa9_write_phase.py`, `pa10_dma_probe.py` |
| B20 cartridges | `b20_dma_probe.py` |
| YROW.CPR, MAG.CPR | [plus_sprite.asm](../../scripts/diagnostics/plus_sprite.asm) |
| XMOVE.CPR | [plus_xmove.asm](../../scripts/diagnostics/plus_xmove.asm) |
| XENTRY.CPR | [plus_xentry.asm](../../scripts/diagnostics/plus_xentry.asm) |
| PRI alias probe | `pri_alias_probe.py` |

C0 values give the character in which a write or an event falls. SHAKER names
such as "AI/008D" give the test and its address in the SHAKER program.
AmSpirit is an emulator, so its results are never counted as hardware evidence.

## Sync and interrupts

### ASIC-HSYNC-DEFER

- **Rule:** the Gate Array side of CRTC 3/4 sees HSYNC 1 us (one character)
  after the CRTC does. ACCC FR v1.11 §9.3.1 p.52, §15.2.2 p.149, §16.2.2 p.166,
  §16.2.5 p.168.
- **Measured:** CPC 6128 Plus, 2026-12-07, Probe Batch page 2 of 9. All 8 cases
  (R2=50 with R3l=12..15, R2=51 with R3l=11..14) show one more line (+08 ticks
  of 8 us) between R3l=13 and 14 at R2=50, and between R3l=12 and 13 at R2=51.
- **Replayed by:** `make -C sim/plus asic-vs-rephase`,
  `make -C sim/plus run/asic_ga_timing_diff_tests`,
  `make -C sim/plus plus-batch-hardware`.
- **Source:** `local/captures/plus-probe-20261207-hardware/IMG_4419.HEIC`.
- **Open:** the PA7 photographs (V5 and DMA overlap) bound delivery of the
  compatible interrupt to about one character after the raw HSYNC falls. The
  electrical phase inside that character is below the resolution of the probe.
  A measurement finer than one character would settle it.

### ASIC-VSYNC-PARITY

- **Rule:** the parity of the number of HSYNCs before VSYNC moves the interrupt
  resynchronisation by one line. ACCC FR v1.11 §16.2.2 p.166, §16.2.5 p.168.
- **Measured:** CPC 6128 Plus, 2026-12-07, Probe Batch page 3 of 9. All 6 cases
  (R2=50, R3l=14 and 13, gaps of 7, 8 and 28 lines) show one more line for the
  even gap (EVEN8) than for the odd one (ODD7). The parked counter (PARK28)
  equals EVEN8 at both R3l=14 and R3l=13.
- **Replayed by:** `make -C sim/plus asic-vs-rephase`,
  `make -C sim/plus run/asic_ga_timing_diff_tests`,
  `make -C sim/plus plus-batch-hardware`.
- **Source:** `local/captures/plus-probe-20261207-hardware/IMG_4420.HEIC`.
- **Open:** the RTL keeps bit 0 of the 26-line sync counter through the reset at
  VSYNC. That mechanism is inferred from the one-line difference.

### ASIC-VSYNC-GATE

- **Rule:** C-VSYNC, and the 52-line resynchronisation that it triggers, last
  only while the CRTC VSYNC is active. ACCC FR v1.11 §16.2.2 p.165, §16.2.3
  p.167.
- **Measured:** CPC 6128 Plus (CRTC type 3), 2026-12-07, Probe Batch.
  - Page 4 of 9: R3h=1 never raises C-VSYNC and wraps at 0044. R3h=2 is cut
    short when VSYNC falls; R2=40 with R3l=13 and R2=46 with R3l=14
    resynchronise at 000C.
  - Page 5 of 9: with R3h=1 the picture scrolls slowly.
  - Page 6 of 9: with R3h=2, R2=40, R3l=15 the picture scrolls slowly.
- **Replayed by:** `make -C sim/plus asic-vs-rephase`,
  `make -C sim/plus run/asic_ga_timing_diff_tests` (d07),
  `make -C sim/plus plus-batch-hardware` (page 4).
- **Source:** `local/captures/plus-probe-20261207-hardware/`: `IMG_4421.HEIC`
  (page 4), `IMG_4422.HEIC` (page 5), `IMG_4413.HEIC` (page 6).
- **Open:** the pin width below three lines is derived from the delayed HSYNC:
  10 us at R2=40, R3l=13 and 8 us at R2=40, R3l=15, against 11 us in ACCC FR
  §16.2.2 p.165. The pages show the resynchronisation and the scrolling, not
  the pin width in microseconds. A direct measurement of the pin would settle
  it. The Type 4 profile uses the same logic because the ACCC includes Type 4
  in the rule.

### ASIC-DMA-ACK-RASTER

- **Rule:** a DMA interrupt acknowledge preserves a raster request that arrives
  while it is in progress.
- **Measured:** CPC 6128 Plus, 28 September 2026, PA7 DMA overlap. Four pages of
  17 records, eight repeats per row. At offsets s*-3 and s*-2 on all four pages,
  the DMA0 vector (04) is followed by the raster vector (06).
- **Replayed by:** `make -C sim/plus pa7-dma-overlap`,
  `make -C sim/plus b20-ack-diag`.
- **Source:** `local/captures/b34-pa7-20261212/stock/s19/IMG_3981.HEIC` to
  `IMG_3984.HEIC`.
- **Open:** holding a programmed request that coincides with an MRER bit 4 clear
  is a modelling choice.

### ASIC-PRI-COMPARE

- **Rule:** the programmed interrupt is requested 1 us after raw HSYNC starts on
  the programmed line. It is also requested when a PRI write or a line change
  makes the line match while the delayed HSYNC is high.
- **Measured:** original Plus, hardware probes, R0=63.
  - Probe 01: a one-character HSYNC still gives one interrupt per frame
    (IRQ/FRAME=01). Flat-plane markers are at about 136, 135 and 139 dots for
    R3=3, 6 and 11, so the request does not depend on the HSYNC width.
  - Probe 04 (R2=49, R3=11, HSYNC on C0=49..59): a PRI write to the current line
    at C0=45..60 gives an interrupt and one at 61..63 does not (IRQ/FRAME=16).
  - Probes 05 to 09 (R3=8, PRI=7): R2=49, 57, 58, 62 and 63 give
    IRQ/FRAME=01, 02, 02, 02 and 02.
  - Probes 19 and 20 (V2 cartridge, 2026-09-27, PRI=7): raw HSYNC ends exactly at
    the start of the PRI line. R2=56 with R3=8 and R2=50 with R3=14 both give
    IRQ/FRAME=02, one request at the line entry and one ordinary request.
- **Tested by:** `make -C sim/plus run/asic_pri_tests` (pr09 to pr12) checks the
  rule, not the probe program.
- **Source:** probes 19 and 20 are
  `local/task-archives/plus-hw-probes-2026-09-27/real_hw/19.jpg` and `20.jpg`.
- **Open:** the single comparator on inputs delayed by one character is
  inferred. AmSpirit matches every original-Plus probe screen.
  - The plasma, sphere and Wolverine scenes of the CRTC3 demo (R2=50, R3=14) need
    the line-entry request of probe 20.
  - Written accounts of the ordinary phase differ: the revised Arnold V
    specification names the trailing edge of the monitor HSYNC, and Kevin
    Thacker's notes give about 10 us.
  - The palette chain of the title FF2 relies on the PRI write case: it changes
    PRI from 46 to 48 at C0=52 of line 48.

### ASIC-PRI-LINE8

- **Rule:** PRI is compared with a nine-bit line number whose top bit must be 0,
  so lines 256 and above never match. Revised Arnold V specification §2.4.
- **Measured:** original Plus, 2026-09-27, PRI alias probe. The four PRI/R6 pairs
  100/25, 10/25, 10/34 and 255/25 (decimal) each give 32 interrupts in 32
  intervals.
- **Regression:** `make -C sim/plus run/asic_pri_tests` (pr02) checks the same rule
  with the PRI=&37 of Copter 271, whose title screen depends on it. It fires on
  line 55 and skips line 311.

### ASIC-PRI-MASK

- **Rule:** a nonzero PRI masks a pending CPC-compatible request without clearing
  it, and PRI=0 exposes the request again. Revised Arnold V specification §2.4;
  Kevin Thacker, "Extra CPC Plus Hardware Information".
- **Measured:** CPC 6128 Plus, 2026-12-19, WALK page 2. The MASK row writes
  PRI=100 and then PRI=0 before it observes the interrupt. It reads 01 0001, the
  same as the CONTROL row. MRER bit 4 writes at offsets -6 to +2 give 01 0001,
  and at +3 and +4 give 00 FFFF.
- **Replayed by:** `make -C sim/plus plus-session-hardware`,
  `make -C sim/plus run/asic_pri_tests` (pr08).
- **Source:**
  `local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4504.HEIC`.
- **Open:** AmSpirit shows the same retained request. Separate latches are also
  needed by the demo Eerie Forest: a shared latch delivers the old request at
  its first `EI` / `JP (IX)` exit.

### ASIC-DCSR-B7

- **Rule:** DCSR bit 7 is 1 after power-on, before any interrupt, and only an
  interrupt acknowledge changes it.
- **Measured:** CPC 6128 Plus.
  - 2026-12-07, Probe Batch page 7 of 9, part 1. DCSR reads 80 about 3 lines
    after a cold reset, following the 17-byte unlock loop (COLD0), after a PRI
    match before line 52 with no acknowledge (COLD1), and after 52 lines
    (COLD2).
  - 2026-12-06, B20DCSR, B20PPR, B20PAUSE, B20REPEAT and B20COLLIDE.
- **Replayed by:** `make -C sim/plus b20-dma-hardware`,
  `make -C sim/plus plus-batch-hardware`,
  `make -C sim/plus run/asic_pri_tests` (pr01, pr06, pr15).
- **Source:** `local/captures/plus-probe-20261207-hardware/IMG_4424.HEIC`;
  `local/captures/hardware-session-2026-12-06/plus-6128plus/`: `IMG_4399`
  (DCSR), `IMG_4395` (PPR), `IMG_4396` and `IMG_4397` (PAUSE), `IMG_4398`
  (REPEAT), `IMG_4400` (COLLIDE).

### ASIC-VECTOR-EMPTY

- **Rule:** a second acknowledge pulse in the same M1 with no request pending
  returns source 4.
- **Measured:** Gerald's physical trace of 29 July 2017 shows the raster vector
  06, then the empty vector 04, inside one M1 window.
- **Replayed by:** `make -C sim/plus b20-ack-diag`.
- **Source:** <https://oldwiki.cpcwiki.eu/imgs/7/7e/IM2_Plus_Ack_Bug.png>.
- **Open:** the value returned by any other acknowledge with no request pending
  is unknown. The RTL returns source 0.

## DMA

### ASIC-DMA-ENABLE

- **Rule:** a DCSR enable written in C0=53 or earlier starts its channel on the
  current line, and one written in C0=54 on the next. A running lower channel leaves one more slot
  for a higher channel.
- **Measured:** CPC 6128 Plus.
  - 2026-12-05, PA8 page 1 (R0=63, R2=51, R3=&8C), eight identical repetitions
    per row. An enable
    written by `LD (&6C0F),A` at C0=50..53 starts its lists on the current line,
    and at C0=54 on the next. Steady enables put DMA1 or DMA2 3 us, and both
    channels 4 us, after the PRI=10 reference. `PAUSE 1` adds exactly one line
    (+68 us).
  - 2026-12-05, PA8 page 2 covers the split acknowledge of the board logic
    (IC116, in `rtl/Amstrad_motherboard.v`).
  - 2026-12-05, PA9 page 1. `LD (nn),A`, `LD (HL),A` and `LD (IX+0),n` give the
    same boundary for their write M-cycle: C0=53 is caught and C0=54 is not.
  - 2026-12-06, PA10 page 3. ADD at C0=54 gives 32 22 (channels 1+2) and 61 41
    (channels 0+1) on lines L0/L1. SOLO at C0=54 gives 04 10 or 02 20.
- **Replayed by:** `make -C sim/plus pa8-dma-aperture`,
  `make -C sim/plus pa9-write-phase`, `make -C sim/plus pa10-dma-phase`.
- **Source:**
  `local/captures/pa8-dma-aperture-probe/hardware-6128plus-2026-12-05/`
  (`IMG_4389` page 1, `IMG_4390` page 2),
  `local/captures/pa9-write-phase-probe/hardware-6128plus-2026-12-05/`
  (`IMG_4391`),
  `local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4394`.
- **Open:** the RTL stores the enables when the write strobe ends and samples
  them at the CCLK that closes each fetch slot.
  A C0=53 write strobe ends 11 core ticks before the first slot closes, and the
  exact point inside that interval is unmeasured. In the T80 model the IX write
  strobe of C0=54 starts before the closing CCLK of the first fetch cycle and
  ends after it; that placement comes from the model, not from hardware.

### ASIC-DMA-W1C

- **Rule:** a DCSR write that overlaps a DMA INT instruction clears the flag that
  the INT sets.
- **Measured:** CPC 6128 Plus.
  - 2026-12-06, PA10 page 3. An `LD (IX+0),n` clear at C0=55 that overlaps the INT reads
    01 00 on lines L0/L1. The earlier `LD (nn),A` clear at C0=54 gives 41 00. An
    IX enable held at C0=55 over a plain STOP starts DMA0 again (01 40), unlike
    the plain STOP (00 00).
  - 2026-12-06, B20COLLIDE adds the 37/F2 clear control, with POST=80.
- **Replayed by:** `make -C sim/plus pa10-dma-phase`,
  `make -C sim/plus b20-dma-hardware`.
- **Source:** `local/captures/hardware-session-2026-12-06/plus-6128plus/`:
  `IMG_4394` (PA10 page 3), `IMG_4400` (B20COLLIDE).
- **Open:** the RTL suppresses the INT during the whole write strobe and stores
  the enables when it ends. The photograph shows the status after each line
  only. A read inside the strobe would be needed to see more.

### ASIC-DMA-REPEAT

- **Rule:** `REPEAT N` runs the body N times, and N=0 counts as 1. In a combined
  REPEAT and LOOP word, LOOP is tested first and REPEAT then loads a new count
  and address.
- **Measured:** CPC 6128 Plus.
  - 2026-12-06, B20REPEAT.
  - 2026-12-07, Probe Batch page 8 of 9, DMA0. REPEAT N=0..4 gives LN=1, 1, 3,
    5, 7, or N-1 backward branches. CMB1=0004, CMB2=0003 and CMB3=0000, which
    excludes a combined word that does nothing or that runs REPEAT first.
  - 2026-12-08, Open-items Probe page 6 of 6. After a taken REPEAT 9 with LOOP
    (word 6009), the CPU redirects SAR to `LOOP, STOP`. The LOOP branches back to
    INT+STOP on every channel: LN=0002, DCSR=C0/A0/90, DF=00 over four
    repetitions. The combined word therefore leaves a nonzero count and the
    address of the next word. A cleared count would give 80, and the old address
    FFFF. Control rows confirm that a SAR write keeps the loop state. Section B
    repeats BASE, REP3, CMB1 and CMB2 on channels 0, 1 and 2 with identical
    counts (0000 0005 0004 0003).
  - 2026-12-19, WALK page 5. The redirected LOOP targets `NOP, LOOP, INT+STOP`.
    On all channels 6003 (after an initial REPEAT of 2, 3 or 4), 6005 and 6009
    give LN=0006, 000A and 0012: one redirected LOOP, N-1 NOP/LOOP pairs, then
    INT+STOP. A plain REPEAT 3 also gives 0006.
- **Replayed by:** `make -C sim/plus b20-dma-hardware`,
  `make -C sim/plus plus-batch-hardware`,
  `make -C sim/plus plus-openitems-hardware` (page 6),
  `make -C sim/plus plus-session-hardware`,
  `make -C sim/plus run/asic_dma_tests` (d22).
- **Source:** `local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4398`,
  `local/captures/plus-probe-20261207-hardware/IMG_4425.HEIC`,
  `local/captures/plus-openitems-20261208-hardware/IMG_4440.HEIC`,
  `local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4511.HEIC`.
- **Open:** the counts give the remaining branches for these words only. The
  internal reload sequence and other flag combinations, including the 6013 word
  with INT in d22, are inferred.

### ASIC-DMA-SAR-WRITE

- **Rule:** a SAR write in C0=54 or earlier redirects the fetch of the current
  line. From C0=55 the old word runs first.
- **Measured:** CPC 6128 Plus, 2026-12-06, PA10 page 1. Writes up to C0=54 read
  41 00 on lines L0/L1, and from C0=55 they read 01 41. The `LD (IX+0),n` write
  at C0=54 runs the replacement word exactly once, like `LD (nn),A` and
  `LD (HL),A`.
- **Replayed by:** `make -C sim/plus pa10-dma-phase`.
- **Source:** `local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4392`.
- **Open:** the slot selects the channel first and keeps its address open until
  the next CCLK. The point inside that clock where the ASIC stops accepting
  writes is unmeasured.

### ASIC-DMA-PPR-LAUNCH

- **Rule:** the first interval of a PAUSE uses a PPR written in C0=55 or earlier.
  A write in C0=56 misses it.
- **Measured:** CPC 6128 Plus, 2026-12-06, PA10 page 2, LAUNCH. A write up to
  C0=55 gives LN=0010, and one at C0=56 leaves the old first interval (LN=0009),
  for `LD (nn),A`, `LD (HL),A` and `LD (IX+0),n`.
- **Replayed by:** `make -C sim/plus pa10-dma-phase`.
- **Source:** `local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4393`.
- **Open:** the RTL loads PPR one CCLK after the PAUSE operation. The exact
  instant between the C0=55 and C0=56 writes is unmeasured.

### ASIC-DMA-PPR-LIVE

- **Rule:** a PPR write during a PAUSE ends the current prescaler interval. It
  does so on this line for writes in C0=50..52 and on the next line from C0=53,
  even when the value does not change.
- **Measured:** CPC 6128 Plus, 2026-12-06.
  - PA10 page 2, LIVE. Writes at C0=50..52 give LN=0000 and from C0=53 LN=0001,
    for `LD (nn),A`, `LD (HL),A` and `LD (IX+0),n`.
  - B20PPR: rewriting PPR0 with the same value also advances the pause.
- **Replayed by:** `make -C sim/plus pa10-dma-phase`,
  `make -C sim/plus b20-dma-hardware`.
- **Source:** `local/captures/hardware-session-2026-12-06/plus-6128plus/`:
  `IMG_4393` (PA10 page 2), `IMG_4395` (B20PPR).
- **Open:** the RTL ticks at the CCLK that closes the dead cycle. The edge inside
  that character is unmeasured.

### ASIC-DMA-EXEC-FLAG

- **Rule:** DCSR bit 3 reads 1 in the 1 us after each executed instruction, and
  for the eight execute cycles of a LOAD.
- **Measured:** CPC 6128 Plus, 2026-12-08.
  - Open-items Probe page 5 of 6. INT+STOP, STOP, INT, NOP, PAUSE, REPEAT and a
    taken LOOP all give B3=02 at BINS 05-05 (two repetitions). Channels 1 and 2
    do the same (A8, 98). All three channels together give 06 at 07-09.
    `LOAD R0` holds the bit for 16 reads over 05-0C, its eight execute cycles.
    The bit reads 0 outside those bins.
  - Follow-up Probe page 3 of 3 sweeps DCSR and gives the same bit 3 values.
- **Replayed by:** `make -C sim/plus plus-openitems-hardware` (page 5),
  `make -C sim/plus plus-followup-hardware` (page 3),
  `make -C sim/plus b20-dma-hardware`. The last one matches every ST cell except
  bit 3 in three of them. PPR0 0F and 00 PAUSE 0 read C8 on hardware and
  C0 in replay. RAM 07 REPEAT reads C0 on hardware and C8 in replay.
  Changing the guest launch time can reproduce each table separately.
  No single offset also preserves all the collision results. The original
  launch phases are unknown.
- **Source:** `local/captures/plus-openitems-20261208-hardware/IMG_4439.HEIC`;
  `IMG_4433` (Follow-up Probe page 3).
- **Open:** CPU reads land at one phase of each microsecond, so the edges inside
  the bin have not been seen. The RTL flag spans the CCLK period after each
  execute edge. A LOAD extended by a colliding PPI access is untested; the RTL
  flag follows the extension.

## Registers and bus

### CART-XPR

[RASM](https://github.com/EdouardBERGE/rasm#extended-cartridge-xpr-and-cpr-as-true-existing-hardware-usage)
selects a 512 KiB block by reading page 0 at `&3FFF` minus the block
number. The [ACE-DL comparison](https://github.com/rgiot/bemu/blob/master/validation/hardware_tests/bigcart/README.md)
shows that an unavailable block leaves the mapping alone and that upper ROM
`&80` works too. The core returns the old block's byte and switches on
completion. The selector byte and reset to block zero are inferred.

**Tested by** `make -C sim/plus run/p0_boot_tests d5-cart-timing`.
To check this on a Plus with a physical extended cartridge, put different
bytes at the selector offset in each block. From RAM, save the selector
read and the next page-zero byte, try an absent block, then reset and
identify the boot block. No original hardware measurement is available yet.

### ASIC-OPEN-BUS

- **Rule:** a read in the ASIC page that no register answers returns the last
  byte read on the memory bus.
- **Measured:** CPC 6128 Plus, 2026-09-28, hardware probes V4 screen 29.
  Absolute reads return the operand high byte (50, 68), and `LD A,(HL)` returns
  its opcode, 7E.
- **Replayed by:** `make -C sim/plus d5-asic-audit`.
- **Source:** `IMG_3971`.

### ASIC-REG-WRITE

- **Rule:** CRTC registers and the register index store when the write strobe
  ends, or when RS changes within one strobe. ACCC FR v1.11 §4.4.3 p.26 puts the
  update by `OUT (C),r` in the fourth microsecond. The fragmented strobes of a
  write with A13=0 store at the end of the first fragment (§12.5 p.103).
- **Measured:** original Plus, SHAKER A2/C 0009: a change of the R8 display skew
  takes effect within the line.
- **Replayed by:** `make -C sim/plus run/asic_video_tests`.
- **Open:** the photograph shows a live change, not the storage edge. Storing at
  the end of the strobe, for every register and the index, is inferred.

### ASIC-ROMDIS-MF2

- **Rule:** on the 6128+ and 464+, a Multiface 2 that is paged in replaces the
  cartridge at &0000-&3FFF. Its ROM answers &0000-&1FFF and its RAM
  &2000-&3FFF. The upper cartridge page, the expansion ROM board and the ASIC
  page at &4000-&7FFF stay visible. The GX4000 has no Multiface: F11 and
  `OUT &FEE8` do nothing.
- **Basis:** the Arnold V specification, issue 1.5, §2.8 lets ROMDIS from the
  expansion bus disable the cartridge ROM wherever it is mapped. The Multiface
  uses ROMDIS to replace the lower ROM on a classic CPC. The GX4000 has no
  expansion port.
- **Tested by:** `make -C sim plus-rom-board-test` (production T80, synthetic
  ROMs) and `make -C sim/plus run/plus_mmu_tests`.
- **Open:** no Multiface has been measured on an original Plus. The rule is
  inferred from the specification. It does not show that a real Multiface 2, or
  its original software, works on a Plus. To settle it, fit a Multiface 2 to a
  6128 Plus with a cartridge program running and the lower ROM enabled. Press
  the stop button, then read &0066 and write and read &2100 from the Multiface.
  Page it out and compare &2100 in the cartridge and in main RAM.

## CRTC counters and addressing

### ASIC-R0-TERMINAL

- **Rule:** a late restore of R0 can miss the nominal wrap. Lowering R0
  below C0 does not force an immediate end of line. The model compares C0
  for equality with stored R0. See ACCC FR v1.11 §13.1 p.104 and the
  widening deadlines in §13.6.3 p.125.
- **Measured:** original Plus.
  - SHAKER A4 shows the ordinary `OUT (C)` and `OUTI` deadlines.
  - 22 November 2026, B31R0.CPR (`snap 1`). At OUT start phases C0vs=3B–3E
    the ordinary port BD gives `1100` and the ROM-select alias 9D gives
    `1110`. The alias extends the line at 3D and misses one slot later.
  - 22 November 2026, R0REST.CPR (`realplus.HEIC`). On the last raster
    before VSYNC, two BD writes start six characters apart. At target
    OUT start phases C0vs=3C and 3D, widening 63→127 gives PPI VSYNC
    pairs `0/1` and `1/1`. Restoring 127→63 gives `1/1` and **`0/1`**.
    Both columns agree and CONTROL reads OK. The late restore still reads
    low after the nominal wrap and high at the later read.
  - 19 December 2026, 6128 Plus, WALK P4 (`IMG_4509.HEIC`). For offsets
    −2, −1, 0, +1 the probe writes R0 near the end of the raster before
    VSYNC, reads PPI B0, restores 63, then reads B0 and STATUS1. Both
    columns give `00 00 FE` except R0=1 at +1 (`01 00 FE`) and R0=2 at
    0 and +1 (`01 01 FE`). All three OUT controls give `00 01 FC`.
  - WALK P4TAG (`IMG_4510.MOV`) sets R1 to the target R0 on a visible
    split. During the red flashes, the stripe below the split in the upper
    block stays left (base) or moves right (SSA). In the same offset order
    R0=0, 1, 2 give `LLLL`, `LLLR`, `LLRR`. These transitions agree with
    the early P4 reads. Frame 49 (one-based) shows the left stripe for
    R0=0 at −2.
- **Discriminator:** replacing stored equality with C0≥R0 in the model
  gives a right stripe for R0=0 at −2 and `1/1` for the late R0REST restore.
- **Replayed by:** `make -C sim asic-r0-terminal-test` runs the four timed
  R0REST trials once each after PPI calibration and checks both guest
  result bytes. `make -C sim/plus plus-session-hardware` runs the standalone
  P4 and P4TAG programs with the same timed trials as WALK, checking both
  P4 columns and all twelve stripe positions.
- **Open:** R0REST brackets the delay between two samples (about 6.5 and
  371.5 characters after the nominal wrap in the T80 replay). The model
  adds 256 characters by counting through eight-bit overflow. Neither
  the exact length nor the comparator phase was measured. Time the next
  VSYNC edge relative to the writes on a Plus to narrow the interval.
  `make -C sim/plus run/asic_video_tests` (t01e) checks the inferred
  overflow sequence for a mid-line write of 10.

### ASIC-R0-ZERO

- **Rule:** when a write of R0=0 starts at C0=0 and spans the next character
  edge, that edge ends the line, and C4/C9 keep counting. ACCC FR v1.11 §13.5
  p.123.
- **Measured:** original 6128 Plus, SHAKER AI/008D (PPI samples of VSYNC).
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t04o).
- **Source:** <https://shaker.logonsystem.eu/images/cpc/CPC/AI_CRTC3_A.webp>.
- **Open:** the phase at which the ASIC accepts the zero is unmeasured. The model
  reproduces the photographed samples only.

### ASIC-R1-ENTRY

- **Rule**. Both ASICs compare C0 with R1 on entry to each character for
  the next row address. Split capture uses live R1. ACCC FR v1.11 §17.3
  p.181 says the condition applies “immédiatement sur une ligne” and can
  recur on the same line. Applying a new match retroactively to the
  current character contradicts the 009A display in the replay below.
  Section 17.5.2 p.187 gives Types 3 and 4 a common deadline for R1=0
  at the border. The diagram concerns blanking only.
- **Measured**. [Original Plus](https://shaker.logonsystem.eu/images/cpc/CPC/AO_CRTC3_I.webp)
  and [40226 on SHAKER AO 009A](https://shaker.logonsystem.eu/images/cpc/CPC/AO_CRTC4_I.webp).
  On the 40226 the eight-line pattern continues into the lower display.
  The [0099 control](https://shaker.logonsystem.eu/images/cpc/CPC/AO_CRTC4_H.webp)
  also continues. These are observations of the image.
- **Replay**. In the 40226 production CPU replay of 009A the program
  changes R1 from 64 to 63 inside character 63 on the last raster.
  Comparing at the end of that character advances the next row from
  `3000` to `303F` and leaves only 14 repeats. Comparing at entry keeps
  the source row and all 25 repeats. The 0099 control is unchanged.
  The committed check `make -C sim crtc-type4-blank-test` isolates the
  critical write from the program and checks the next fetch address.
  Earlier and inverse writes test the inferred rule.
  `make -C sim/plus run/asic_video_tests` checks the 40489.
- **Open**. The address and sampling edge are inferred. Sweep the write
  strobe across C0=63 on each ASIC with distinct bytes in both source
  rows to measure the physical window.

### ASIC-ROW-LATCH

- **Rule:** outside IVM, the next row address is captured at C0=R1 on every line
  whose displayed raster (after vertical soft scroll) is at or past R9. Arnold V
  specification §2.5.
- **Measured:** original Plus, hardware probes.
  - V3 screen 24 (R9=3, offset 0) advances once per four-line row. Screen 25
    (R9=3, offset 2) advances on raw rasters 1, 2 and 3 of each row.
  - Probe 15 (R9=11, offset 5): the displayed rasters are
    5,6,7,0,1,2,3,4,13,14,15,8 and the capture happens on raw rasters 8, 9 and
    10. The address moves on by three source rows per character row, and the
    visible row labels are 00, 03, 06, and so on. AmSpirit is identical.
- **Tested by:** `make -C sim/plus run/asic_video_tests` (t08e, t08j) checks the
  rule, not the probe program.

### ASIC-SPLIT-TERMINAL

- **Rule:** with R5=0, the last line of the frame (C4=R4, C9=R9) captures the
  split address at C0=R0. Other lines capture it at C0=R1. Revised Arnold V
  specification §2.3.
- **Measured:**
  - Original Plus, hardware probes V3 screen 21: SSA rewritten on line 311 at
    about C0=52, after R1=40, is the address that line 1 of the frame displays.
    Control screen 22 rewrites it at about C0=30.
  - CPC 6128 Plus, 2026-12-19, WALK page 3 sweeps SSA and SPLT writes around the
    end of the line for R5/R1=0/40, 8/40 and 0/63. The last offset that takes
    the new value is 0 on both scales in all three geometries.
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t08l),
  `make -C sim/plus plus-session-hardware`.
- **Source:** `IMG_4505.MOV`, `IMG_4506.MOV` and `IMG_4507.MOV` in
  `local/captures/hardware-session-2026-12-19/6128-plus/phone/`.
- **Open:** the RTL uses the live R0 here. The order of events when an R0 write
  spans the end of the line is unmeasured, and so is the assumption that this
  comparison shares its deadline with the vertical counters.

### ASIC-SPLIT-ADJUST

- **Rule:** the split comparator also works on vertical-adjustment lines.
- **Measured:** CPC 6128 Plus, 2026-09-28, hardware probes.
  - V4 screen 27 captures at adjustment indexes 0, 1 and 8. Index 8 is the alias
    of index 0, because only three raster bits are compared.
  - V4 screen 28: with R5=16, an SPLT armed after R1 on the last normal line has
    no effect.
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t08m, t08n, t08o).
- **Source:** `IMG_3969` (V4 screen 27).
- **Open:** in AmSpirit Lite 1.15.1 an SPLT armed late, at about C0=48 of the
  last adjustment line, is accepted, and the split address shows from line 1 of
  the frame. The RTL therefore captures at C0=R0 on that line. A Plus run that
  arms SPLT early and late on that line would settle the edge. The same emulator
  accepts an early enable on the last normal line, which also has no hardware
  control. The additional interlace line is untested.

### ASIC-SPLIT-HELD

- **Rule:** a split captured on the last line of the frame survives the start of
  the next one. Line 0 shows R12/R13 and line 1 onwards the split address.
- **Measured:** original Plus, hardware probes.
  - Probe 11: SPLT=55 matches line 311 through the eight-bit compare, and gives
    that picture. AmSpirit is identical.
  - V3 screen 23: with a vertical scroll offset of 7, red remains through line
    55. A row capture on line 0 replaces the held split.
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t08k).

### ASIC-HSYNC-COLLISION

- **Rule:** if C0 reaches R2 on the edge that should end HSYNC, the pulse does
  not end. ACCC FR v1.11 §15.3.1 p.150, §15.3.2, §15.3.5 p.153.
- **Measured:** CPC 6128 Plus, 19 December 2026, P6.CPR, both runs. HS16 (R0=15,
  R2=0, R3l=0) gives 00 FFFF, no interrupt in 480 polling iterations. HS15 gives
  01 00C2 and HS17 gives 01 0079.
- **Replayed by:** `make -C sim/plus plus-session-hardware`.
- **Source:** `IMG_4512.HEIC` (WALK) and `IMG_4539.HEIC` (P6 alone) in
  `local/captures/hardware-session-2026-12-19/6128-plus/phone/`.
- **Open:** the interrupt count does not show raw HSYNC, and it does not prove
  that the pulse lasts for ever. Applying the rule to the 16-character width
  (R3l=0) is inferred. A capture of the HSYNC signal would settle it.

### ASIC-HSYNC-LIVE-R2

- **Rule:** an R2 write that sets the position C0 is about to reach still starts
  HSYNC there. ACCC FR v1.11 §15.3.5 p.153.
- **Measured:** original Plus, SHAKER AR B1/B2 (00B5/00B6) and A3 A1/A2. The
  photographed screens match an HSYNC started by the write.
- **Replayed by:** `make -C sim asic-r0-terminal-test`.
- **Open:** the photographs do not show raw HSYNC. In the replay, the AR write
  strobe opens at C0=9 and HSYNC starts at C0=10. The RTL compares the written
  value before storing it, because these screens lose the HSYNC if only the
  stored R2 is compared. The physical comparator window is unmeasured.

### ASIC-HSYNC-LIVE-R3

- **Rule:** an R3 write that sets the width C3 is about to reach still ends HSYNC
  there: C3=5 for an `OUT (C)` issued at C0vs=13. ACCC FR v1.11 §14.5.3 p.139.
- **Measured:** original Plus, SHAKER AY/F (00C9) shows the short blanking band.
- **Replayed by:** `make -C sim asic-r0-terminal-test`.
- **Open:** the photograph does not show raw HSYNC. C3=5 comes from the ACCC and
  the replay. The RTL compares the written value before storing it: waiting for
  the end of the strobe would miss the match and add 16 characters, one full
  nibble wrap. The physical comparator window is unmeasured.

### ASIC-VSYNC-R0-ZERO

- **Rule:** VSYNC does not start while R0=0 holds C0 at 0. It is on after R0 is
  widened.
- **Measured:** original 6128 Plus, SHAKER AI/008D. Each R0=0 group reads VSYNC
  0/1/1/1, and each R0=1 group 1/1/1/1.
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t04o).
- **Source:** <https://shaker.logonsystem.eu/images/cpc/CPC/AI_CRTC3_A.webp>.
- **Open:** ACCC FR v1.11 §13.5 p.123 and §16.4.4 p.172 do not define when the
  VSYNC starts here. The RTL holds the event until C0 first moves. The exact
  phase, and register writes while the event is held, are unmeasured.

### ASIC-IVM-VSYNC-WIDTH

- **Model limit:** for a Plus IVM midpoint start on an ordinary body row
  with R3h>0, the model keeps VSYNC active for R3h full lines after the
  partial line. STATUS1 bit 5 goes low on the last full line. The frame
  origin, adjustment, additional line and R3h=0 keep the normal count.
- **Basis:** ACCC FR v1.11 §16.1 p.161 counts lines at C0=0. The midpoint
  start (§19.7.3 p.219) and STATUS1 definition (§21.3.4.1 p.248) do not
  establish this extra line. On 27 November 2026, AmSpirit runs of SHAKER
  DU G16 (03D2, R3h=7) and variants at 1 and 2 supported it. Fitted MiSTer
  and AmSpirit charts agreed for matching entry phases. The original Plus
  photograph cannot resolve the disputed terminal line.
- **Tested by:** `make -C sim/plus run/asic_video_tests` (t04j, t04m and
  the DU G16 VSYNC and STATUS1 test).
- **Open:** on an original Plus, sample PPI B0 and STATUS1 bit 5 across
  the final two lines for R3h=1, 2 and 7, distinguishing midpoint and
  line-start pulses. Compare R8=3 with R8=1.

### ASIC-STATUS1-R3H0

- **Rule:** with R3h=0, STATUS1 bit 5 is high for the fifteen lines from VSYNC
  and low elsewhere. ACCC FR v1.11 §21.3.4.1 p.248.
- **Measured:** original Plus, SHAKER DU 03C0: 297 low and 15 high reads.
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t07d).

### ASIC-STATUS2-B0

- **Rule:** STATUS2 bit 0 is low at the end of the last body line, never during
  adjustment. ACCC FR v1.11 §11.2.6 pp.85-86, §21.3.4.2 p.249.
- **Measured:**
  - Original Plus, SHAKER DU 03C0.
  - CPC 6128 Plus, 2026-12-19, P1V3.CPR. With R8=3 and R9=7 there are two lows
    per field pair, 36 and 37 lines apart at R5=0, and 44 and 45 at R5=8.
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t07h, t07k),
  `make -C sim/plus plus-status2-hardware`.
- **Source:** <https://shaker.logonsystem.eu/images/cpc/CPC/DU_CRTC3_D.webp>;
  `local/captures/hardware-session-2026-12-19/6128-plus/phone/IMG_4544.HEIC`.
- **Open:** when C9 steps past R9 in IVM, the RTL uses the row-end condition
  (ACCC FR §19.8.4 pp.235-236). Live R9 writes and other bits are unmeasured.

### ASIC-STATUS2-B4

- **Rule:** STATUS2 bit 4 stays high when R5=0. Otherwise it pulses high on the
  last character of the frame. This refines ACCC FR v1.11 §21.3.4.2 p.249, whose
  table says "Always 1".
- **Measured:** original Plus.
  - SHAKER DU: high throughout with R5=0, and a pulse on the last character with
    R5=8.
  - 22 November 2026, STAT2EDG.CPR (R8=1, R5=8): the short field pulses at the
    end of the R5 lines, and the long field at the end of the additional
    interlace line (§19.6.4 p.218).
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (t07h, t07i).
- **Source:** <https://shaker.logonsystem.eu/images/cpc/CPC/DU_CRTC3_D.webp>.
- **Open:** R8=3, live writes to R5 or R0, and the internal decoder are
  unmeasured. The RTL reuses its frame-end conditions.

### ASIC-STATUS2-B57

- **Rule:** on the additional interlace line without adjustment, STATUS2 bits 5
  and 7 show the pattern of C9=0. With adjustment, bit 7 is low, and bit 5 is
  high only if R5 is below R9. ACCC FR v1.11 §19.6.4 p.218, §21.3.4.2 p.249.
- **Measured:** CPC 6128 Plus.
  - 2026-12-19, P1V3 and P1R96: both modes give the C9=0 pattern without
    adjustment. R5=1 with R9=6 keeps bit 5 high and clears bit 7.
  - 2026-11-22, STAT2B57.CPR: R5=7 or 8 with R9=7 clears both bits.
  - 2026-12-19, P1SWEEP: the change of bit 5 falls at R5=R9 for R8=1 with R9=3,
    6 and 7.
- **Replayed by:** `make -C sim/plus plus-status2-hardware`,
  `make -C sim/plus run/asic_video_tests` (t07j, t07k).
- **Source:** `local/captures/hardware-session-2026-12-19/6128-plus/phone/`:
  `IMG_4544.HEIC` (P1V3), `IMG_4546.HEIC` (P1R96), `IMG_4547.HEIC` (P1SWEEP);
  `IMG_4257.HEIC` (STAT2B57).
- **Open:** the RTL compares the live registers. Static settings cannot separate
  that from a value kept from the adjustment. A write to R5 or R9 during the
  additional line would.

## Video

### ASIC-SPRITE-ROW

- **Rule:** X, Y and magnification are live within a line. The signed
  offset from the current origin and the scale determine both coverage
  and the source pixel. A sprite can reappear when it grows again or
  first appear after the beam has passed its new X.
- **Measured:** GX4000, YROW.CPR (IMG_5308–5309) and MAG.CPR
  (IMG_5350, IMG_5353–5354), 25 December 2026. YROW alternates
  contrasting rows over red. No red shows through. MAG switches
  between 2× and 4× with fixed controls on either side. Five bands
  extend to dot 64 in the lower group. The gap to the right control
  stays dark on every line. Closing the sprite only when the beam
  equals its width misses the edge after a late shrink and crosses
  the gap on at least eight lines at any boot phase.
- **Measured:** GX4000, XMOVE.CPR (IMG_5367 and IMG_5369), 25 December
  2026. The upper sprite alternates between X=280 and 288 at 4×. Both
  photos show the old bars followed by the new bars on 15 lines in
  each direction within the overlap. None of the 3,584 overlap samples
  exposes the red background. A single missing dot could be unresolved.
- **Measured:** the lower pair in IMG_5367 and IMG_5368 compares Y
  against vertical 2×↔4×. The 6 µs between stores cancels the 96 dots
  between panels. The magnification edges lie about four dots farther
  right in both directions. Across nine paired edges per quantity,
  the mean delays in the two photos are 4.17 and 3.97 dots for colour
  (lines 4–31), 4.28 and 4.10 for coverage (lines 32–63).
- **Measured on GX4000** with XENTRY.CPR (IMG_5370), 25 December 2026.
  The right window starts at X=344, line 0 just below the ruler.
  On lines 5, 18, 31, 44 and 57 red paper gives way to blue near
  dot 15, then white at dot 32. X moved from 376 to 344 while the
  beam was between them. The beam met neither origin while it was
  selected. Waiting for an origin would leave the line red. Restarting
  at source column zero would put the white edge near dot 47.
- **Measured in IMG_5370** on ten other lines where both positions
  cover the beam. The 48 dots from X to Y stores plus the 160 dots
  between windows make one 208-dot loop. X lagged Y by 0.26 dot on
  average moving left and led by 0.52 moving right (five of each,
  mean X−Y of −0.13 dot). The two agree to about one 16 MHz dot.
  The 30 Y edges place the loop start near dot 143 in the photo,
  predicting all five clear entries and all 480 bar centres per window.
- **Basis:** revised Arnold V §2.1 says attribute writes leave the
  sprite enabled. It also describes a cut until the new position is
  reached. YROW and XMOVE show continued display in the overlap.
  XENTRY shows that the sprite can appear after the new origin has
  passed. The core follows the GX4000 in these cases.
- **Replayed by** the [GX4000 sprite probes](../../scripts/diagnostics/README.md#gx4000-sprite-attributes)
  on the production T80 with a free starting phase per cartridge.
  XMOVE checks the bars and wings independently of the lower panels,
  which must share one Y phase and one four-dot delay. XENTRY uses Y
  to predict late entries and checks both directions of X movement
  against that same phase across the full 60 lines.
- **Tested by:** `make -C sim/plus p4-sprites-regs` checks live Y,
  source rows and columns, shrinking and growing after the 2× edge,
  the bars and wings after X moves in both directions and the late
  entry and colour boundary in XENTRY. It checks the delay through
  all four write aliases, including held stores.
  `make -C sim/plus d5-asic-audit` checks the first affected RGB dot
  for both directions of the vertical change at normal speed and Fast.
- **Model limits** include applying each X or Y change on its write
  dot. XENTRY measures relative timing and cannot exclude a one-dot
  gap. Both X probes change only the low byte at positive positions
  with 4× enabled. Repeat the paired test across a high-byte change,
  signed wrap or an enable transition to check those cases.
- **Model limits:** sample both scales on the next falling PHI, exactly
  four 16 MHz dots (250 ns) after the start of a CPU store. The photos
  establish a relative delay and cannot reliably distinguish adjacent
  dots or time either register from /WR. Applying the same delay to
  width fits MAG. Pair width, 1× and disable writes with Y to test
  those cases, and sample RGB alongside /WR to resolve absolute timing.
  A store stretched by WAIT could distinguish the next falling PHI
  from the release of /WR. The held-store test pins the former as a
  model choice until that measurement.

### ASIC-DISPLAY-SKEW

- **Rule:** a change of the R8 display skew within a line reaches the display
  after the register is stored. ACCC FR v1.11 §19.2.3 pp.194-195.
- **Measured:** original Plus, SHAKER A2/C 0009. The comparison puts the display
  response 31 to 94 master clocks after the point where the RTL stores R8.
- **Replayed by:** `make -C sim/plus run/asic_video_tests` (live display skew).
- **Open:** the RTL uses the skew value of the preceding character. A finer
  measurement would show where in the 31 to 94 clock window the change falls.

### ASIC-MIXED-BYTE

- **Rule:** when the mode changes after a short HSYNC, the next byte uses the new
  mode's pens for all 8 dots. Its first four dots shift at the old mode's rate
  and the last four at the new one. A single dot visible at the end of the
  horizontal blank still uses the old decoder.
- **Measured:** CPC 6128 Plus.
  - 2026-12-08, Follow-up Probe pages 1 and 2 of 3: all 32 single-bit bands agree for 0->2,
    2->0, 2->1 and 1->0.
  - 2026-12-08, Open-items Probe pages 2 to 4 of 6: all 48 single-bit bands agree
    for 0->1, 1->2, 1->3, 3->1, 2->3 and 3->2. Mode 3 shifts at the Mode 0 rate:
    0->1 band 0x80 shows YYYY.... and 2->3 band 0x08 shows C...YYYY.
  - 2026-12-19, WALK page 8 (RT4K capture, snap 5): in band 33, olive precedes black
    for 0->3 and follows it for 3->0.
- **Replayed by:** `make -C sim/plus plus-followup-hardware`,
  `make -C sim/plus plus-openitems-hardware`,
  `make -C sim/plus plus-session-hardware` (pen order for 0->3 and 3->0),
  `make -C sim/plus run/asic_mode_latch_tests`.
- **Source:** `local/captures/plus-probe-20261207-hardware/`: `IMG_4431.HEIC`
  (0->2, 2->0), `IMG_4432.HEIC` (2->1, 1->0);
  `local/captures/plus-openitems-20261208-hardware/IMG_4436.HEIC` to
  `IMG_4438.HEIC`.
- **Open:**
  - The photographs fix the pens, not the circuit. They fit a one-way shifter
    like that of the 40010, where a mode change alters the rate and the decoder
    but never bits already shifted out.
  - For 0->3 and 3->0 only the pen order was checked. This rule and a clean
    decode agree there, so the shift rate is not tested.
  - The AR 0x55/0xAA and BI 0xF6/0x28 vectors are simulation controls with
    several bits set. The BI photographs show the blank band but not the phase
    of the glyph dots.
  - The rule for the 40226 comes from ACCC FR v1.11 §9.3.4.5 pp.69-73 only.

### ASIC-HBLANK

- **Rule:** both edges of the 40489 horizontal blank are one dot ahead of the
  character grid, a 15-dot delay in this pipeline.
- **Measured:** CPC 6128 Plus (40489), 2026-12-09, Window-edge Probe page 1 of 4,
  R2=49, R3=15, R1=64. With HSYNC on C0=49..63 the blank runs from C0=48 dot 15
  to C0=63 dot 14. The last dot of the hidden character (63.15) is shown before
  C0=0, and 63.14 and 63.13 are black. Dots 48.13 and 48.14 are shown; 48.15,
  49.0, 49.1 and the rest of C0=49 are black.
- **Replayed by:** `make -C sim/plus plus-window-probe` (page 1),
  `make -C sim asic-blank-alignment-test`.
- **Source:** `local/captures/plus-window-20261209-hardware/IMG_4441.heic`.
- **Open:** the 40226 starts its blank on the 19th Mode 2 pixel where the 40489
  uses the 17th. That comes from ACCC FR v1.11 §14.7.2 p.144 and has no hardware
  capture here. The 15-dot offset was first seen in AmSpirit Lite 1.17.1.

### ASIC-SNA-SCROLL-LINE

- **Rule:** the SNA v3 format does not hold the horizontal soft scroll delay
  line. After a restore with SSCR[3:0] not 0, up to 15 pixels show pen 0 where
  the uninterrupted run shows its pending pens.
- **Open:** this is a limit of the format, not a hardware question.
  `make -C sim sna-round-trip-test` runs with SSCR=0 and does not cover it.

## External RAM

### ASIC-RAM-WRITE

- **Model limit.** While the ASIC register page is mapped at &4000–&7FFF,
  the core blocks SDRAM writes there, even with a RAM card selected.
  The [CPC RAM expansion design notes](https://github.com/revaldinho/cpc_ram_expansion/wiki)
  advise disabling the expansion before mapping the ASIC page. Software
  that depends on a simultaneous write to external RAM may differ.
- **Open measurement.** Select C4 on a Plus with a card, write a marker to
  the mapped ASIC page, unmap it and read the same address through C4.
  Repeat with the internal second 64 KB alone on a 6128 Plus.
