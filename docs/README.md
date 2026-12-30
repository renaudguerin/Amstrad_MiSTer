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
`MODEL LIMIT` marks an inferred rule and its scope. Each marker's ID
leads to the [hardware evidence](evidence/README.md) behind it. See also the [40010 circuit and timing investigation](ga40010.md).

## Sync filter and CRT response

Some CPC demos change the horizontal sync pulses partway down the screen.
On a real monitor, a vertical line can bend sideways and take several
scanlines to straighten again. Sending those pulses directly to a modern
scaler risks losing the picture altogether.

The **CTM-644 (exp.)** mode (V1) uses two timing signals in
parallel. The [sync filter](../rtl/crt_filter.v) supplies regular horizontal
timing and a capture window for MiSTer. The [monitor model](../rtl/crt_response.sv)
listens to the Gate Array's original sync pulses and estimates where the
CTM644 beam would start each line. It shifts the RGB samples inside that
window. This lets the picture drift and recover while the scaler keeps
lock. Nothing feeds back into the CPC's timing or interrupts.

Choose a mode under **Audio & Video → Video sync**. **Full** is the default.
**CTM-644 (exp.)** models the monitor's response to sync pulses. The optional
HDMI filters for the phosphor pattern and beam shape are separate.

| Mode | Timing sent to the scaler | Picture |
|---|---|---|
| Full | Filtered | Standard pixel timing corrections |
| CTM-644 (exp.) | Delayed filtered timing with experimental vertical recovery | Native dot cadence with simulated line displacement |
| Raw CRT | Gate Array sync and raw blanking | For a physical CRT or diagnostics. HDMI may lose lock |
| Raw pixels | Same capture window as Full | Native pixel order and Gate Array vertical blanking |

- **Full:** normal play with clean filtered timing.
- **CTM-644 (exp.):** simulated monitor reaction to sync tricks.
- **Raw CRT:** a real 15 kHz CRT, or sync diagnostics.
- **Raw pixels:** an HDMI-safe, untouched baseline — same filtered capture
  window as **Full** (so HDMI stays locked), with no **Full** horizontal
  pixel-shift or extra-byte corrections, no **CTM-644 (exp.)** beam
  displacement or vertical recovery, and raw Gate Array vertical blanking
  applied straight to the pixels. Use it to compare against **Full** or
  **CTM-644 (exp.)** on a flat screen and tell what the CPC itself emitted
  apart from what the filter or monitor model moved.

**Saved settings migration:** **Full** and **Raw CRT** keep their saved option
bits from earlier builds (`Developer → Output`). Saved **Raw pixels** and
**CTM-644 simulation** choices swap places (`1`↔`3`), so re-select and save if
you used either mode. **Screen color** replaces **Display** as one shared row
for classic CPC, Plus and GX4000 (**Color**, **Green (GT-65)**,
**White (MM-12)**, **Amber**, **Cyan**; **Color (ASIC)** is removed from
classic CPC). **Color** stays `0`; old classic **Color (ASIC)** value `1`
becomes **Green (GT-65)**, the former Plus field is ignored, and unused saved
value `5` falls back to **Color**. Re-select and save any non-**Color** choice
once.

In **CTM-644 (exp.)** and **Raw CRT**, **Border**, **Pixel clock** and
**Scandoubler Fx** are greyed out and ignored. Your saved choices apply again
in **Full** or **Raw pixels**. Use the CTM-644 video filter preset for
scanlines in **CTM-644 (exp.)**.

For a comparison, switch between **Raw pixels** and **CTM-644 (exp.)** on
the same scene. Leave scanlines and the HDMI shadow mask off at first.
The mask is applied after scaling, so when enabled it stays fixed as the
picture moves across it.

On SHAKER D3, the model reproduces the direction of lock or drift on
203 of 204 pages. With the narrowest pulses (R3=3), the peak position
differs from the photographed CTM644 by an average of 7.2 Mode 2 dots
in the third field. With wide pulses (R3=6) the average is 4.6 dots.
With two extra narrow pulses on each line of the test band (PAIR 06),
the model fails to recover before the next field. The top of the ruler
bends on MiSTer and stays straight on the CTM644. See [monitor measurements](evidence/classic.md#vid-ctm-track).

The horizontal model can shift a line by up to 112 Mode 2 dots in either
direction. Some sync patterns on
the real tube exceed that range. [Vertical loss of lock](../rtl/crt_response_vertical.sv)
is an approximation. Changing **Screen color** to **Green (GT-65)**
still uses the same receiver.

## Snapshots

Use **Load snapshot** to read an SNA file. On a running classic CPC, a v3
snapshot identifying a Plus computer or GX4000 selects that model. A
running Plus machine keeps its model. Apply the intended classic CRTC
and Gate Array before restoring a classic image. The file does not record
the Gate Array. Supply the same firmware and expansion
ROMs. For a Plus image, apply its model and load its cartridge first.

**Developer → Save snapshot** closes the menu, publishes a v3 image to DDR3
and asks MiSTer Main to save it. A Main with Amstrad snapshot support
writes `saves/Amstrad/snapshot_001.sna`, using the first free number, and
shows the file name. The released Main has no such support yet. It shows
"Snapshot captured in DDR3" and writes no file. An unofficial
[test build of Main](https://github.com/renaudguerin/Main_MiSTer/releases/tag/amstrad-test-20261229)
adds it, for this core only. The
[host reader](../scripts/hardware-loop/sna_pull.py) copies the image out
over SSH with either Main.
The image contains a 256-byte header, 64 or 128 KiB of RAM and, on Plus
and GX4000, a `CPC+` chunk. [Restore limits](known-issues.md)

Saves and restores use only the standard v3 fields: the v1 registers,
the runtime counters and flags at `A9`–`B4`, and the `CPC+` chunk. The core
writes no private data, so other emulators read its images and it reads
theirs the same way. Restore loads each field into its owner on one
character edge and starts hidden state at reset or idle. The display may
differ from an uninterrupted run during the first frame only.

[Header decoder](../rtl/plus/plus_sna_header.v) ·
[Profile selection](../rtl/Amstrad_motherboard.v)
