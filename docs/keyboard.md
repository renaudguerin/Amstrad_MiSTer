# Amstrad keyboard mapping

**To type a BASIC line, press the main Enter key. To use the firmware's `RUN"` shortcut, press Ctrl + AltGr.** These use two different Amstrad keys, RETURN and ENTER. The core sends the actual key presses, so games and programs that read the keyboard directly see the same distinction.

## Compact keyboards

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

## Typing punctuation and French BASIC

The core maps physical key positions. **Hardware → Firmware language** determines what appears on screen on a classic CPC. On Plus computers the system cartridge supplies the layout. Changing the PC's operating system language has no effect on a keyboard plugged into MiSTer.

For the CPC key immediately left of Right Shift, use either of these positions.

- **Left of 1**, below Esc on most keyboards. Look for the grave accent on US keyboards, `²` on French keyboards or `º` on Spanish keyboards.
- **Between Left Shift and the first letter** on ISO keyboards. This is usually `\\` on UK keyboards and `< >` on French and Spanish keyboards. US ANSI keyboards omit it.

With French firmware, type **A** then either key to get `A$`. Hold Shift with that same key for `@`. With English or Spanish firmware you get `\\` and, with Shift, a grave accent. Danish firmware gives `;` and `+`.

Both Shift keys always send SHIFT. If you previously used Right Shift for Backslash or COPY, use the positions above or Left Windows instead. Old Right Shift settings are ignored. You can keep your saved configuration.

### Other keys by position

Letters, top-row digits, Space, Tab, Esc, Caps Lock and the four arrows follow their CPC positions. The table uses US legends to identify the remaining positions. Read across each row from the named key. The CPC columns show unshifted characters on the bundled 6128 firmware.

| PC positions from left to right | English CPC | French CPC |
| --- | --- | --- |
| Two after 0, `-` and `=` | `-` `^` | `)` `-` |
| Two after P, `[` and `]` | `@` `[` | `^` `*` |
| US backslash above Enter, or ISO key immediately left of Enter on the home row | `]` | `#` |
| Two after L, semicolon and apostrophe | `:` `;` | `M` `ù` |
| Four after N, M through slash | `M` `,` `.` `/` | `,` `;` `:` `=` |

For example, the ordinary US period position sends key 31. It types a colon in French BASIC. **Page Down** always sends the separate CPC function key **f.**, which software can redefine.

## Full-size numeric keypad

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

## Core shortcuts

With the menu closed, **Left Alt + F1** toggles tape sound, **Left Alt + F2** rewinds the tape, **F11** activates Multiface 2 when available and **Left Alt + F11** resets the machine. **F12** opens MiSTer's menu.

Use **Ctrl + Right Alt** alone for the firmware shortcut. Adding Left Alt can trigger [MiSTer's default reset combination](https://mister-devel.github.io/MkDocs_MiSTer/basics/keyboard/). If letters control a joystick or mouse, switch MiSTer back to normal keyboard mode.
