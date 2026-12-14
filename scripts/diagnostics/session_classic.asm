; Technical information sourced from the Amstrad CPC CRTC Compendium
; by Longshot (CC BY-NC-ND), French v1.11. Normal 4 MHz CPC with CRTC0.
    org 0x4000
    jp early
    jp late
    include "session_common.inc"

    ifdef R0
; FR §§13.2.5 p.109, 13.7.2.1 p.127. Both writes go to BD00.
; ED51 shortens R0 from 59 to 1 at 0/6/5 on the motherboard.
; ED59 widens on 1/6/8. EDA3 defers to the next raster. The two
; samples distinguish VS admitted on row 8 from a missed row step.
early:
    ld a,'E' : ld hl,early_code : jr launch
late:
    ld a,'L' : ld hl,late_code
launch:
    di : ld sp,0xbff0
    ld (label),a : ld de,tail : ld bc,6 : ldir
    ld a,63 : ld (0xbee4),a
    call init
    call sync
    delay 72*64+128
    crtc 4,8
    crtc 9,8
    delay 58*64+58-128-28-14-14-16
    crtc 7,8
    crtc 0,59
    ld bc,0xbd00 : ld de,0x013f : ld hl,0xbee4
    ds 10,0
first:
    out (c),d
tail:
    ds 6,0
    ds 31,0
    sample 0x7ffd
    ds 87,0
    sample 0x7ffe
    call normal
    ld de,0xc000+11*80+36
    ld a,(label) : call glyph : inc de
    ld a,(0x7ffd) : call digit
    ld a,(0x7ffe) : call digit
    halt
early_code: db 0,0,0,0xed,0x59,0
late_code:  db 4,0,0xed,0xa3,0,0
label: db 0
    else
late:
early:
    di : ld sp,0xbff0
    call init

    ifdef INK
; FR §9.2.2 pp.49-50. Same I/O phase in all three bands.
; The reference line in each pair leaves the full bright bar intact.
    ld hl,0xc000 : ld de,0xc001 : ld bc,0x3fff
    ld (hl),255 : ldir
    ld ix,0xc000 : ld b,25
.row:
    push bc
    ld b,8 : push ix
.mark:
    ld (ix+29),0 : ld (ix+30),0x80 : ld (ix+31),0
    ld de,0x800 : add ix,de : djnz .mark
    pop ix : ld de,80 : add ix,de : pop bc
    djnz .row
    macro inkband mode,pen
    ld bc,0x7f8c+mode : out (c),c
    ld c,pen : out (c),c
    ld d,0x4b : ld e,0x54 : out (c),d
    nop : nop
    ds 41,0
    ; Each 128 us iteration spans two physical rasters.
    dup 28
    out (c),e
    ds 29,0
    out (c),d
    ds 91,0
    edup
    endm
    call sync
    delay 72*64+19
.loop:
    inkband 2,1
    inkband 1,3
    inkband 0,15
    delay (312-3*57)*64-3
    jp .loop
    endif

    ifdef SKEW
; FR §18.3.2 p.191. R6=0 already at the origin, R1=40.
    ld hl,0xc000 : ld de,0xc001 : ld bc,0x3fff
    ld (hl),255 : ldir
    crtc 8,16
    crtc 6,0
    halt
    endif
    endif
    assert $ < 0x7f00
