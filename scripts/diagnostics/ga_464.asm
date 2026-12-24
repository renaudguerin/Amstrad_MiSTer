; Gate Array screens B40, B40D, B40P and OUTI, photographed on a CPC 464 and a
; CPC 664 on 23 and 24 December 2026. Built by ga_464.py. 64 KiB, load and run
; at &1000.
;
; Each raster runs one extra HSYNC at C0=20, two characters wide, and asks for a
; new mode inside it. The byte on show at the end of that pulse then
; crosses the mode change. The monitor sync follows at C0=46.
;
; OUTI stays in Mode 2 and compares four ways to end the extra HSYNC at C0=22.
; ga_464.py defines OUTI_SCREEN for it. SAME and CUT run the same instructions.
; Only the width written before the pulse differs.
;
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND 4.0), French v1.11, 9.3.4.2 to 9.3.4.4 pp.55-68
; and 14.5.4 pp.140-142.
END  = 0            ; R3 is 2 before the pulse
SAME = 1            ; as END, then OUTI writes 2 again
CUT  = 2            ; R3 is 14 and OUTI cuts it to 2
JIT  = 3            ; R3 is 14 and OUT (C),r cuts it to 2 (R3.JIT)
    org $1000
    di
    ld sp,$bff0
    im 1
    ld bc,$fa7e     ; disc motor off
    xor a
    out (c),a
    ld bc,$7f8c     ; ROMs off
    out (c),c
    ld c,$c0
    out (c),c
    ld bc,$f782     ; PPI port B in, for VSYNC
    out (c),c
    ld a,$c3
    ld ($38),a
    ld hl,raster
    ld ($39),hl

    ld bc,$bc00
    ld hl,geometry
register:
    out (c),c
    inc b
    ld a,(hl)
    out (c),a
    dec b
    inc hl
    inc c
    ld a,c
    cp 14
    jr nz,register

    ld bc,$7f00
    ld hl,palette
colour:
    out (c),c
    ld a,(hl)
    out (c),a
    inc hl
    inc c
    ld a,c
    cp 17
    jr nz,colour
    ld hl,bitmap
    ld de,$c000
    ld bc,$4000
    ldir

; HALT gives every frame the same interrupt phase.
lock:
    ld sp,$bff0
    ld b,$f5
.low:
    in a,(c)
    rra
    jr c,.low
.high:
    in a,(c)
    rra
    jr nc,.high
    ld bc,$7f9c
    out (c),c
    ei
    halt
    jp lock

; A line starts with R2 selected. BC' = &7Fxx, D' = the mode asked for in the
; extra pulse, E' = the mode of this line, sent again at the monitor sync.
; On the OUTI screen DE' stays &8E8E and HL' points to the width that OUTI sends.
    macro line kind,nextdest,nextsrc
    out (c),a       ; R2=20
    dec b
    out (c),d       ; select R3
    inc b
    if kind >= CUT
    out (c),l       ; width 14
    else
    out (c),h       ; width 2
    endif
    exx
    out (c),d
    if kind = SAME || kind = CUT
    ld b,$be
    outi            ; R3=2, one T state before the OUT below
    exx
    else
    exx
    ds 3,0
    if kind = JIT
    out (c),h       ; R3=2 while C3=2 ends the pulse
    else
    ds 4,0
    endif
    endif
    out (c),l       ; width 14 for the monitor sync
    dec b
    out (c),c       ; select R2
    inc b
    out (c),e       ; R2=46
    exx
    if kind = SAME || kind = CUT
    ld b,$7f
    nop
    out (c),e
    dec hl
    exx
    ds 12,0
    else
    ifdef OUTI_SCREEN
    ds 3,0
    else
    ld de,$8c8c+256*(nextdest)+(nextsrc)
    endif
    out (c),e
    exx
    ds 14,0
    endif
    endm

raster:
    di
    ifdef OUTI_SCREEN
    ds 2137,0       ; to the first test line, less LD HL
    else
    ds 2140,0       ; to the first test line
    endif
    ld b,$7f
    ld de,FIRST
    ifdef OUTI_SCREEN
    ld hl,width
    endif
    out (c),e
    exx
    ld bc,$bd02
    ld de,$032e
    ld hl,$828e
    ld a,20
    dec b
    out (c),c
    inc b
    include "lines.inc"
    jp lock
geometry:
    db 63,40,46,$8e,38,0,25,30,0,7,0,0,$30,0
palette:
    incbin "palette.bin"
    ifdef OUTI_SCREEN
width:
    db $82
    endif
bitmap:
    incbin "plate.bin"
    assert $ < $bff0
