# Documentation

- [Keyboard mapping and shortcuts](#amstrad-keyboard-mapping)
- [ROM setup and expansion slots](../roms/README.md)
- [Known issues](known-issues.md)
- [Roadmap](roadmap.md)
- [Hardware evidence](evidence/README.md)
- [40010 Gate Array timing investigation](ga40010.md)
- [Building the core](building.md)
- [Simulation tests](../sim/README.md)
- [Credits and attribution](../CREDITS.md)

The RTL and simulation suite are the source of truth for implementation details. CRTC timing rules cite Longshot's [Amstrad CPC CRTC Compendium](https://shaker.logonsystem.eu/), with direct observations on original hardware taking precedence. In RTL comments and tests, `HARDWARE VERIFIED` marks a behaviour measured on a real machine, and `MODEL LIMIT` marks an inferred rule. Each marker ID links to its entry in [hardware evidence](evidence/README.md).

## Sync filter and CRT response

Classic CPC demos frequently alter horizontal sync pulses mid-screen. On a real Amstrad monitor, the beam bends sideways and takes several scanlines to settle back into alignment. Sending those irregular sync pulses straight to a modern HDMI scaler usually causes the display to lose lock.

Choose how the core handles video sync under **Audio & Video → Video sync** (**Full** is the default):

| Mode | Output timing | What it is for |
|---|---|---|
| **Full** | Filtered, HDMI-safe | Default for normal play and demos. Keeps HDMI locked while shifting finished pixels to follow sync-width changes. |
| **CTM-644 (exp.)** | Filtered capture window with simulated monitor beam movement | Simulates how an Amstrad CTM-644 CRT bends, drifts and settles in response to unusual sync pulses while keeping HDMI locked. |
| **Raw CRT** | Unfiltered Gate Array sync and blanking | For a real 15 kHz CRT monitor or sync diagnostics. HDMI displays may lose lock. |
| **Raw pixels** | Same HDMI-safe capture window as Full, untouched pixels | Shows what the CPC emitted before Full's horizontal adjustments or CTM-644's beam movement, with raw vertical blanking. Useful for side-by-side comparison. |

### How CTM-644 (exp.) works

The experimental **CTM-644** mode runs two timing paths in parallel. The [sync filter](../rtl/crt_filter.v) generates steady horizontal timing so MiSTer's HDMI output stays locked, while the [monitor model](../rtl/crt_response.sv) tracks the Gate Array's original sync pulses and shifts each scanline inside the capture window where a CTM-644 beam would land. Nothing feeds back into CPC timing or interrupts.

In **CTM-644 (exp.)** and **Raw CRT**, **Border**, **Pixel clock** and **Scandoubler Fx** are disabled (your saved settings return when you switch back to **Full** or **Raw pixels**).

### Optional CTM-644 HDMI presets

The core models **where each scanline lands**, while the optional HDMI presets (`Amstrad_CTM644.zip` on [Releases](https://github.com/renaudguerin/Amstrad_MiSTer/releases)) model **how the phosphor dots and scanlines look**, calibrated from real photographs of our own CTM-644 monitor. Extract the zip to your SD card root (merging `Filters`, `Gamma`, `Shadow_Masks` and `Presets`).

- Start with **Amstrad CTM644 (no mask)** in MiSTer's video processing menu; it reproduces the beam shape at any resolution.
- Try **Amstrad CTM644** at fixed 1080p or 1440p to add the phosphor slot pattern. It darkens the image and automatically disables the mask below 1080 lines; switch back to the no-mask preset if you see moiré.
- Recommended settings: **Aspect ratio → Original**, **Screen color → Color**, **Pixel clock → 16MHz** and **Scandoubler Fx → None** (where selectable), with your display set to 1:1 pixels and sharpening/overscan off.
- Note that loading a MiSTer video preset saves MiSTer's video settings immediately (separately from the core's own settings). Because the shadow mask is applied after scaling, switch it off first when comparing **Raw pixels** against **CTM-644 (exp.)**.

**Measured accuracy and limits:** On SHAKER D3, the model matches the direction of horizontal lock or drift on **203 of 204** pages. Average peak-position error against photographs of a real CTM-644 is 4.6 Mode 2 dots on wide pulses (`R3=6`) and 6.2–7.2 dots on the narrowest pulses (`R3=3`). Horizontal displacement is capped at ±112 Mode 2 dots. On closely spaced double-sync stress patterns (PAIR 06), the model recovers too slowly and bends the top of the test ruler where the real monitor stays straight. [Vertical loss of lock](../rtl/crt_response_vertical.sv) is an approximation. See the [monitor measurements](evidence/classic.md#vid-ctm-track) for full details.

## RAM expansion

Choose **Expansions → RAM expansion**, then **Reset & apply changes** on the same page. The choice stays with the core when you change models. The GX4000 hides the option and always has 64 KB.

The menu shows the size of the card. It uses the same banks as the second 64 KB inside a 6128 or 6128 Plus. Those machines hide **64KB** because it would add no memory. If you selected **64KB** on a 464, the 6128 shows **None** and the 464 shows **64KB** again when you switch back, unless you changed the setting on the 6128.

| RAM expansion | 464, 664 or 464 Plus total | 6128 or 6128 Plus total |
| --- | ---: | ---: |
| None (default) | 64 KB | 128 KB |
| 512KB | 576 KB | 576 KB |
| 1MB | 1088 KB | 1088 KB |
| 64KB | 128 KB | Hidden |

The 6128 and 6128 Plus now default to **128 KB**. The official core and earlier builds of this one always had the expansion fitted, so select **512KB** or **1MB** if your software used it. BASIC still reports free space in its current memory map. Software has to switch banks to use the extra RAM.

## Snapshots

Use **Load snapshot** from the main menu to restore a `.SNA` file:

- On a classic CPC, loading a v3 snapshot created on a Plus or GX4000 automatically switches to that model. On a running Plus machine, the current model stays selected.
- Classic v2 and v3 files select the computer by machine type. Loading a smaller file leaves your selected card in place.
- A dump above 64 KB or a `MEM1` chunk gives a computer at least 128 KB of RAM until reset. A dump above 128 KB or any chunk from `MEM2` to `MEM8` gives it at least 576 KB. The GX4000 stays at 64 KB. The loader accepts raw and compressed memory chunks and ignores RAM beyond 576 KB.
- Snapshots do not include firmware, expansion ROMs or cartridge images, so load the same ROMs and cartridge first.
- For classic snapshots, select and apply the matching CRTC and Gate Array beforehand (the SNA format does not record the Gate Array).

**Developer → Save snapshot** closes the menu, writes a standard SNA v3 image to DDR3, and signals MiSTer Main to save it:

- The optional [test build of MiSTer Main](https://github.com/renaudguerin/Main_MiSTer/releases/tag/amstrad-test-20270101) saves the snapshot to `saves/Amstrad/snapshot_001.sna`, using the next free number. The earlier `amstrad-test-20261229` build refuses snapshots above 128 KB.
- On stock Main, copy the image from DDR3 over SSH with [`sna_pull.py`](../scripts/hardware-loop/sna_pull.py) before taking another snapshot.

A snapshot saves 64 KB or 128 KB on a stock machine or one with a 64 KB card. With a 512 KB or 1 MB card it saves **576 KB**. The upper 512 KB of a 1 MB card is never saved. The core refuses to save while a page in that half is selected.

Saving 576 KB freezes the machine for about a quarter of a second. Avoid saving during disk or tape activity.

The standard 256-byte header gives the size of the RAM dump. All saved RAM follows in one continuous block. Plus and GX4000 snapshots end with a `CPC+` chunk. Older builds of this core restore only the first 128 KB of a 576 KB snapshot. See [known issues](known-issues.md) for format limits.

Implementation references: [Header decoder](../rtl/plus/plus_sna_header.v) · [Restore contract](../rtl/sna_apply.v) · [Profile selection](../rtl/Amstrad_motherboard.v)

## Amstrad keyboard mapping

**To type a BASIC line, press the main Enter key. To use the firmware's `RUN"` shortcut, press Ctrl + AltGr.** These use two different Amstrad keys, RETURN and ENTER. The core sends the actual key presses, so games and programs that read the keyboard directly see the same distinction.

### Compact keyboards

| Amstrad key | PC keyboard | Logitech K400 Plus | BASIC key number |
| --- | --- | --- | ---: |
| RETURN | Main Enter | Enter | 18 |
| ENTER | Right Alt (AltGr), End or keypad Enter | AltGr or Fn + → | 6 |
| COPY | Left Windows or Insert | Left Windows | 9 |
| f. | Page Down | Fn + ↓ | 7 |
| f1–f9 | F1–F9 | F1–F9 | See below |
| f0 | F10 | F10 | 15 |
| Backslash on English CPC, dollar on French CPC | Key left of 1 or ISO key beside Left Shift | Either position if present | 22 |
| DEL | Backspace | Backspace | 79 |
| CLR | Delete | Delete | 16 |
| SHIFT | Either Shift | Either Shift | 21 |
| CTRL | Either Ctrl | Either Ctrl | 23 |

Use Fn with the top row if your keyboard sends media controls by default. The [K400 Plus setup guide](https://m.media-amazon.com/images/I/91J5IIJRM%2BS.pdf#page=5) shows the navigation combinations. MiSTer receives the resulting key, so Fn itself has no mapping in the core.

On **Apple keyboards**, use Left Command for COPY, Right Option for ENTER, Return for RETURN and the backward Delete key for DEL. On compact models, try Fn + Delete for CLR, Fn + ↓ for f. and Fn + → for ENTER. These combinations depend on the keyboard and MiSTer's Linux driver sending the corresponding PC navigation keys.

### Typing punctuation and French BASIC

The core maps physical key positions. **Hardware → Firmware language** determines what appears on screen on a classic CPC. On Plus computers the system cartridge supplies the layout. Changing the PC's operating system language has no effect on a keyboard plugged into MiSTer.

For the CPC key immediately left of Right Shift, use either of these positions.

- **Left of 1**, below Esc on most keyboards. Look for the grave accent on US keyboards, `²` on French keyboards or `º` on Spanish keyboards.
- **Between Left Shift and the first letter** on ISO keyboards. This is usually `\\` on UK keyboards and `< >` on French and Spanish keyboards. US ANSI keyboards omit it.

With French firmware, type **A** then either key to get `A$`. Hold Shift with that same key for `@`. With English or Spanish firmware you get `\\` and, with Shift, a grave accent. Danish firmware gives `;` and `+`.

Both Shift keys always send SHIFT. If you previously used Right Shift for Backslash or COPY, use the positions above or Left Windows instead. Old Right Shift settings are ignored. You can keep your saved configuration.

#### Other keys by position

Letters, top-row digits, Space, Tab, Esc, Caps Lock and the four arrows follow their CPC positions. The table uses US legends to identify the remaining positions. Read across each row from the named key. The CPC columns show unshifted characters on the bundled 6128 firmware.

| PC positions from left to right | English CPC | French CPC |
| --- | --- | --- |
| Two after 0, `-` and `=` | `-` `^` | `)` `-` |
| Two after P, `[` and `]` | `@` `[` | `^` `*` |
| US backslash above Enter, or ISO key immediately left of Enter on the home row | `]` | `#` |
| Two after L, semicolon and apostrophe | `:` `;` | `M` `ù` |
| Four after N, M through slash | `M` `,` `.` `/` | `,` `;` `:` `=` |

For example, the ordinary US period position sends key 31. It types a colon in French BASIC. **Page Down** always sends the separate CPC function key **f.**, which software can redefine.

### Full-size numeric keypad

**Input → Keypad** selects the following mappings. The dedicated navigation keys, main keyboard and F1–F10 work in either mode.

| Keypad | Numbers (default) | Symbols |
| --- | --- | --- |
| 0, 5 | f0, f5 | COPY |
| 1 | f1 | ENTER |
| 2, 4, 6, 8 | f2, f4, f6, f8 | Down, Left, Right, Up |
| 3 | f3 | f. |
| 7, 9 | f7, f9 | f7, f9 |
| Decimal | f. | CLR |
| Enter | ENTER | ENTER |
| Plus, multiply | Shift + key 28, Shift + key 29 | Same |
| Minus, divide | Key 25, key 30 | Same |

The operator keys follow the English CPC layout. Other firmware can print different characters. The BASIC key numbers for f0 through f9 are `15, 13, 14, 5, 20, 12, 4, 10, 11, 3` respectively.

### Core shortcuts

With the menu closed, **Left Alt + F1** toggles tape sound, **Left Alt + F2** rewinds the tape, **F11** activates Multiface 2 when available and **Left Alt + F11** resets the machine. **F12** opens MiSTer's menu.

Use **Ctrl + Right Alt** alone for the firmware shortcut. Adding Left Alt can trigger [MiSTer's default reset combination](https://mister-devel.github.io/MkDocs_MiSTer/basics/keyboard/). If letters control a joystick or mouse, switch MiSTer back to normal keyboard mode.
