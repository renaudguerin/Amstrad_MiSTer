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
`MODEL LIMIT` marks an inferred rule and its scope. The classic
Gate Array uses the decap-derived circuit as its topology and phase
reference. The FPGA video serializer also includes a behavioural
adaptation. [Evidence policy](../AGENTS.md#preserve-hardware-evidence) ·
[Gate Array lineage](../CREDITS.md)

## Snapshots

Use **Load snapshot** to read an SNA file. On a running classic CPC, a v3
snapshot identifying a Plus computer or GX4000 selects that model. A
running Plus machine keeps its model. Apply the intended classic CRTC
before restoring a classic image. Supply the same firmware and expansion
ROMs. For a Plus image, apply its model and load its cartridge first.

**Developer → Save snapshot** publishes a v3 image to DDR3. The
[host reader](../scripts/hardware-loop/sna_pull.py) copies it out over SSH.
The image contains a 256-byte header, 64 or 128 KiB of RAM and, on Plus
and GX4000, a `CPC+` chunk. [Restore limits](known-issues.md)

The core's header extension uses `E8–EB` for `MiST`, `EC` for the
extension version, `ED` for the CPU's M1/T1 lead in master clocks and
`EE–FF` followed by `B8–CF` for extra state. The top three bits of `CF`
identify the video profile. Values 0, 1 and 2 match the corresponding
classic CRTC type. Value 3 means classic Type 4 and value 4 means
Plus/GX4000. The standard CRTC field at `A4` still reports 4 for Type 4
and 3 for Plus/GX4000. A valid extension supplies the CPU lead on any
profile. The CRTC and Gate Array use the extra state only when the profile
matches. A foreign v3 file or a mismatched profile seeds video from standard
SNA fields, which cannot recover all phase, address history or field parity.

For Type 4 and Plus/GX4000, bit 5 of byte `C0` records a mode change
waiting for the video decoder on the next master clock. Older saves left
this bit clear. If saved on that exact edge, they can resume with the
previous display mode until the next mode transfer.

[Header decoder](../rtl/plus/plus_sna_header.v) ·
[Profile selection](../rtl/Amstrad_motherboard.v)

## Classic Gate Array video timing

The [40010 schematic](../rtl/GA40010/40010-simplified_V03.pdf) is the
reference for the circuit. Gerald reconstructed it from die photographs
([2016 account](https://www.octoate.de/2016/09/21/gate-array-aka-amstrad-40010-schematics/)).
The sheets carry a warning that the design was unverified on a real
40010. The synchronous FPGA translation in `489f340`
makes timing choices of its own, and upstream `121baba` later qualified
its synchronous mode strobe so short sync pulses that never raise
shaped HSYNC cannot trigger a mode change.

[The classic serializer](../rtl/GA40010/video.sv) uses the upstream
eight-bit shift register and its LOAD, SHIFT and KEEP equations. A shift
discards the outgoing bit. The mode used to decide whether to shift can
change while a byte is in flight.

Two decisions govern a mode change in flight.

* **Mode acquisition.** While shaped HSYNC is high, the mode follows
  the requested bits. A hold register retains them when the pulse ends.
  Sampling at 64 MHz captures pulses as short as one system clock.
  The 16 MHz enable publishes the mode to the shift controls.
* **Colour lookup.** The pen width travels with the ink or border select.
  An ordinary Type 0 transition from Mode 2 to Mode 0 exposes one last
  Mode 2 dot. The [CPU test](../sim/classic_mode_boundary_test.cpp) uses byte
  `CE` from BI `01E4` and expects pen 1 on that dot.
  Decoding it immediately as Mode 0 selects pen 5. The source of this
  delay inside the chip remains uncertain.

The [36AA contact trace](#reading-the-mode-latch-on-the-36aa-die)
supports level-sensitive storage. It cannot establish either lookup
latency or an extra physical register. Blanking still uses the qualified
falling edge and its own validity pipeline. The DAC retains the earlier
Mode 2 palette sample for the common ink-change position.

Snapshot save and restore occur at `CCLK_EN_N` (sequencer state `03`).
The shift and colour refresh commands on this edge are independent of
mode. The display tag recovers ink versus border. The saved byte holds
the current shift register at cursor zero. The loader shifts older bytes
by their saved cursor once on restore. In the classic video extension,
header byte `C4` and bits 1–0 of `C5` are reserved and written as zero. An older core can have a different
byte in flight at the save point. Restoring its state can therefore
change the first few dots compared with an uninterrupted run on this core.

A useful discriminator is a Mode 2 to Mode 0 write late in an R3=6
pulse. On a CPC 664 with CRTC 0, setting one bit at a time in the
source byte produced red on D6, blue on D4, green on D2 and yellow
on D0 in the first exposed Mode 0 band. The Gate Array package marking
on that board is unknown.
Run the [pin test](../rtl/GA40010/r2jit_tb.cpp) and the
[CPU-driven controls](../sim/classic_mode_boundary_test.cpp) with

```sh
make -C rtl/GA40010 obj_r2jit/r2jit_tests
rtl/GA40010/obj_r2jit/r2jit_tests --onehot-only
make -C sim classic-mode-boundary-test
```

At `be0a6d7`, a side-by-side simulation used the
[upstream serializer](https://github.com/MiSTer-devel/Amstrad_MiSTer/blob/6c2c39b6607fc870f5b60ca893c40fb9c873c81f/rtl/GA40010/video.sv)
with this core's accepted inputs. Across the 34 CPU-driven controls
(102,000 active clocks), LOAD, shaped HSYNC and the mode strobe matched.
The upstream serializer passed 8 controls with its own blanking and 26
with this core's DAC mask. This core passed all 34. These are simulation
controls, distinct from the CPC 664 observation above.

A second comparison used the BI64K test disk on a CPC 664 with a Type 0
CRTC (28–29 November 2026). In simulation, run the same BI3 and BI6
programs from their entry point with the 664 ROM and boot inks, press I
and advance with Space to SHAKER `01E5`. Keep the motherboard and output
blanking fixed and switch only the serializer driving RGB. Both paths
pass the width-2 controls at `01E0` and `01E4`.

| R3 low nibble | Photographed dark width in dots | Both simulated widths | Colours across the intact glyph on the 664 and this core | Upstream serializer with this core's blanking |
| --- | ---: | ---: | --- | --- |
| 3 | ≈50 | 48 | red, magenta, red | white, black, white |
| 6 | ≈95 | 96 | magenta, white, magenta | black, white, black |

The colours follow successive raster lines just beyond the dark band.
Correct band width alone misses both differences. The photos constrain
the visible result on that machine. They cannot identify its latch circuit.

To compare a replacement, drive both serializers with the same
buffered byte, display enable, mode request,
qualified strobe, `PHI_N`, palette, blanking and sequencer. Check LOAD
and the first shift before comparing RGB. In the D6 pin test at
`be0a6d7`, both paths load `0x40`. Four master clocks later the fork
still holds `0x40` and the `489f340` serializer has shifted to
`0x80`. Both see the same shaped HSYNC fall eight clocks later, driven
by the Gate Array's internal 4 µs cap. Raw CRTC HSYNC falls one
master clock later.
Applying the current output blanking to the earlier serializer still
leaves only D3 (red) and D1 (blue) in the four-dot witness window, with
D6 dark throughout and only one-dot release fringes on D4, D2 and D0.
Changing output blanking or the display window alone cannot recover the
missing colours. To qualify the physical timing, capture raw
HSYNC, `CCLK`, C-SYNC, video fetch and RGB on a common timebase on a
board with a confirmed 40010 marking.

### Reading the mode latch on the 36AA die

The difference between a level and an edge matters here. With a latch
open during shaped HSYNC, a previously written mode becomes available at
the start of the pulse. A second write can still change it before the
pulse ends. Sampling only the closing edge loses that distinction.

The following is a reading of Sean Riddle's [metal](https://www.cpcwiki.eu/imgs/0/0f/40010_am2_metal.jpg)
and [stripped](https://www.cpcwiki.eu/imgs/c/cf/40010_am2_acid.jpg)
photographs posted by Robcfg. The [CPCWiki archive](https://archive.org/details/wiki-www.cpcwiki.eu-20260414)
also contains both originals. The metal reads AA above 36. Coordinates
below are pixels from the upper left of the full metal image. Align the
stripped image locally on the gate and diffusion contacts.

* Follow D1 and D0 through the two register cells selected together
  with D7 high and D6 low. The stored bits at (6281,2051) and
  (6779,2051) feed the next pair at (6334,1987) and (6831,1987).
* V03's U818 corresponds to the third stage of the HS divider. Its
  reset-high output branches at (3139,6309), crosses under the HS
  tracks and turns north at (6411,6367). Check the long feedthrough at
  x=6483 between y=3836 and 3684 against the stripped layer. The route
  reaches both control gates at (6437,1930) and (6935,1930).
* Each cell has complementary switches. With the control low the input
  drives the storage node. With it high the two-inverter return path
  holds the value. The first decode gates take the outputs directly.
  With L=D1 and R=D0, the gates near y=2294 at x=6593, 6447 and 6500
  give `!(L | R)`, `!(L & !R)` and `!(L | !R)`. These select Mode 0,
  all modes except 2, and Mode 1 respectively.

This supports V03's steady-state decode and suggests transparent storage
at U1003/U1004 where V03 draws rising-edge capture. The photographs
cannot establish the propagation time to the shift and ink controls.
They also leave open which revision was used for V03 and whether the
37AA uses the same circuit.

A useful additional check on CRTC 0 replaces byte five of the ordinary
Mode 2→0 test with `02` and then `0A`. On the first exposed dot after
four shifts, Mode 2 sees D3 alone and Mode 0 sees D3 + 4×D1. This gives
pens 0 and 1 versus 4 and 5. The usual `5D` has D1 clear and cannot
distinguish those lookups. After five shifts both test bytes give pen 0.
CRTC 1 blanks the distinguishing dot on the tested schedule.

### Can a motherboard phase change recover the earlier circuit?

A constant offset fails two independent checks.

* In the [CPU-driven Mode 2→0 cases](../sim/classic_mode_boundary_test.cpp),
  the byte `5D` precedes `A6`. After five shifts the register holds `A0`,
  which selects pen 5. The sixth shift leaves `40` and loses the required
  bit. With the recorded LOADs and original shift gates, the ordinary
  Type 0 case needs the mode event 2–5 master clocks later. The Type 1
  R3 JIT case needs it 8–11 earlier. This constrains the event relative
  to LOAD under these callers. It does not identify the physical latch.
* Delaying raw HSYNC by half a character and video by one byte can
  reproduce the four broad colours in isolation. A character lasts
  1 µs, so this needs about 500 ns. The HSYNC limits from falling CCLK
  are 200 ns for the [HD6845S, pp. 162–163](https://bitsavers.trailing-edge.com/components/hitachi/_dataBooks/1981_HLN062_8_16_bit_Multi-Chip_Microcomputer.pdf#page=163)
  and 300 ns for the [UM6845R, p. 5-29](https://dosdays.co.uk/media/umc/UMC_Data_Book_1986.pdf#page=160).
  Changing clock edge also fails to give half a character. In
  [oscilloscope captures 5–9](https://bread80.com/2021/06/03/understanding-the-amstrad-cpc-video-ram-and-gate-array-subsystem/),
  CCLK spends about five dots high and eleven low. Its edges are 20
  and 44 master clocks apart. Only the serializer LOADs are evenly
  spaced at 32 clocks.

Two other programs constrain the same adjustment. A sweep of 0–64
master clocks of HSYNC delay and zero, one or two delayed video bytes
found no common setting for BI3 and BI6. With one byte delayed, the
photographed BI3 colours require +18…24 clocks and BI6 requires +35…50.
These runs replay the same CPU writes. In a separate Type 0 run with
the upstream Gate Array driving the CPU, a delay of +22 clocks already
misses the interrupt sample on B25 ADD HL,DE pad 1. All eight trials
give `044C` instead of the 664's `044B`.

Using the opening of shaped sync instead gives a common reference for
a mode written before the pulse. On the two CPU schedules, the opening
occurs 132 master clocks after the source origin. With the sampled mode,
the first shift decision using it falls on dot 35 for both. This preserves
the original LOADs and the five shifts from `5D` to `A0`.

## Tracing a horizontal video error

Start at the first point where a signal differs. A character is 64 system
clocks at 64 MHz. A native dot is four of those clocks. An eight-dot byte
delay and an eight-clock delay therefore move the picture by different
amounts.

| Boundary | What to compare |
| --- | --- |
| [Motherboard](../rtl/Amstrad_motherboard.v) | At the selected CRTC, trace the address, display enable and raw sync (`ma_sel`, `ra_sel`, `de_sel`, `hs_sel`, `vs_sel`). The classic Type 4 uses integrated timing even when Plus mode is off. |
| [40010](../rtl/GA40010/ga40010.sv) or [ASIC](../rtl/plus/asic_ga_timing.v) | Compare the shaped pulse (`hsync_ga`) with the raw pulse. Check the fetched byte, mode strobe, pen and palette before comparing output RGB. |
| [Full filter](../rtl/crt_filter.v) and [video transport](../rtl/full_video_transport.v) | The filter reports pulse boundaries and byte displacement. Transport aligns the display blanking aperture and selects a tap from RGB history. On the 40010, `VIDEO_HSYNC_I` blanks colour while `HSYNC_I` still drives chip timing. |
| [Presentation](../rtl/amstrad_video_presentation.v) | Follow the eight-clock delay through sync, field tags and pixels. A qualified Full phase replaces RGB only inside the visible window. Check this boundary before diagnosing the [MiSTer output stage](../rtl/amstrad_video_output.sv). |

For example, a correct dark-band width and incorrect colours after the
band can coexist. The BI comparison above holds the output blanking
constant to separate the two. For a line-position error, compare the
raw pulse and the visible aperture with
`make -C sim classic-r3-position-test asic-r3-position-test`.
The [test index](../sim/TESTS.md) lists the changing-width and receiver
controls.
