; Technical information sourced from the Amstrad CPC CRTC Compendium
; by Longshot (CC BY-NC-ND), French v1.11 §§19.5.2 pp.206-208,
; 19.8.1 pp.220-225. The Z80 sees the row carry at R7 through PPI B.
; Preserve sixteen successive samples so a missing pulse is unambiguous.
    org 0x4000
    jp start
    include "session_common.inc"
start:
    di : ld sp,0xbff0
    call init
    ifdef VIEW
    ; Each RA plane carries rows 6..11 with the first MA and RA encoded
    ; in the first two bytes, followed by two wider unary markers.
    ld hl,tags : ld de,0xc000+6*80 : ld a,8
.copy:
    ld bc,6*80 : ldir
    push hl : ld hl,2048-6*80 : add hl,de : ex de,hl : pop hl
    dec a : jr nz,.copy
    else
    ld hl,title : ld de,0xc000+80*3+5 : call print
    endif
restart:
    ld ix,0x7000
    call rising
    crtc 6,127
    ifdef VIEW
LEAD equ 16
    else
LEAD equ 0
    endif
    macro entry phase,gap
    call align
    delay (6*8+4-LEAD)*64+phase-9
    crtc 9,5
    if gap
    ds gap,0
    endif
    crtc 8,3
    call scan
    endm

    macro steady old,new,line
    call align
    delay (6*8-LEAD)*64-9
    crtc 9,old
    crtc 8,3
    delay line*64-28
    crtc 9,new
    ds 14,0
    call scan
    endm

    macro sweep
    entry 21,0
    entry 21,1
    entry 21,2
    entry 21,3
    entry 21,4
    steady 7,6,3
    steady 6,7,3
    entry 0,0
    entry 1,0
    entry 2,0
    entry 3,0
    endm
    sweep
    ; Allow exactly one ordinary R6 landing to select the other parity.
    call rising
    crtc 6,25
    call rising
    crtc 6,127
    sweep
    ifdef VIEW
    jp restart
    else
    call normal
    ld ix,0x7000 : ld iy,labels : ld de,0xc000+80*5+5
    ld b,11
.line:
    push bc : push de : push iy : pop hl : call print
    ld a,(ix+1) : call hex : ld a,(ix+0) : call hex
    ld hl,11 : add hl,de : ex de,hl
    ld a,(ix+23) : call hex : ld a,(ix+22) : call hex
    ld bc,13 : add iy,bc : inc ix : inc ix
    pop de : ld hl,80 : add hl,de : ex de,hl
    pop bc : djnz .line
    halt
    endif

align:
    ifdef VIEW
    ; Let the previous trial finish before changing the caption.
    call rising
    ld a,ixl : srl a
    ld de,0xc000+3*80+5
    cp 11 : jr c,.first
    sub 11 : push af : ld a,'B' : jr .caption
.first:
    push af : ld a,'A'
.caption:
    call glyph : inc de
    pop af : ld hl,labels : ld bc,13
    or a : jr z,.print
.advance:
    add hl,bc : dec a : jr nz,.advance
.print:
    call print
    call sync
    delay (72+2*8)*64-13-3
    ld bc,0x7f10 : out (c),c
    ld a,0x4c : out (c),a
    ; The macros count from row 0, so restore the same time reference
    ; by subtracting the 16 lines consumed here at both call sites.
    else
    call sync
    delay 72*64-14-3
    crtc 7,7
    endif
    ret
scan:
    delay 64
    ld bc,0xf500 : ld de,0 : ld h,16
.loop:
    in a,(c) : rra : rl e : rl d
    ds 51,0
    dec h : jr nz,.loop
    ld (ix+0),e : ld (ix+1),d : inc ix : inc ix
    crtc 8,0
    crtc 9,7
    ifdef VIEW
    ld bc,0x7f10 : out (c),c
    ld a,0x54 : out (c),a
    else
    crtc 7,30
    endif
    ret
title: db "Z9 VS MASK  FIELD A        FIELD B",0
labels:
    db "PAD 0       ",0,"PAD 1       ",0,"PAD 2       ",0
    db "PAD 3       ",0,"PAD 4       ",0
    db "IVM 7 TO 6  ",0,"IVM 6 TO 7  ",0
    db "C0 0        ",0,"C0 1        ",0,"C0 2        ",0,"C0 3        ",0
    ifdef VIEW
tags:
    incbin "tags.bin"
    endif
    assert $ < 0x7000
