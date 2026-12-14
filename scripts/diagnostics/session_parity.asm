; Technical information sourced from the Amstrad CPC CRTC Compendium
; by Longshot (CC BY-NC-ND), French v1.11 §§13.7.2.2 p.128, 19.5.2 p.206,
; 19.6.1 p.217. Measure ParityR6 indirectly, with the same R8=1 geometry
; on both sides of each row-only increment. The initial parity is unknown.
    org 0x4000
    jp start
    include "session_common.inc"
start:
    di : ld sp,0xbff0
    call init
    ld hl,heading : ld de,0xc000+80*6+6 : call print
    ld ix,0x7000
    macro trial row,shorten,wrap
    call normal
    call rising
    crtc 6,row
    crtc 8,1
    call rising
    call period
    call period
    crtc 8,0
    call sync
    if wrap
    ; Change R9 to the current raster on row zero. The live row
    ; comparison admits it, so every row has one raster.
    delay 72*64+5
    crtc 4,127
    crtc 9,0
    delay shorten*64-5-28+14
    else
    delay (72+shorten)*64+14
    endif
    crtc 7,126
    crtc 0,59
    ld bc,0xbd00 : ld de,0x013f : ld hl,0xbee4
    ds 10,0
    out (c),d
    ds 3,0
    out (c),e
    ; Freeze the result immediately. R6=39 would otherwise be reached
    ; a second time by the ordinary interlace-added line.
    crtc 6,127
    crtc 4,38
    crtc 9,7
    crtc 7,30
    crtc 8,1
    call rising
    call rising
    call period
    call period
    endm
    trial 40,307,0
    trial 39,307,0
    trial 0,123,1
    call normal
    ld ix,0x7000
    ld hl,labels : ld de,0xc000+80*9+6 : ld b,3
.row:
    push bc : push de : push hl
    call print
    ld b,4
.value:
    ld a,(ix+1) : call hex : ld a,(ix+0) : call hex
    inc ix : inc ix : inc de : inc de : djnz .value
    pop hl : ld de,13 : add hl,de
    pop de : ex de,hl : ld bc,160 : add hl,bc : ex de,hl
    pop bc : djnz .row
    halt
; One IN every 64 us. Skip the current VS pulse and count the first
; sample high on the next pulse. The common IN phase avoids edge jitter.
period:
    call rising
    ld hl,0 : ld bc,0xf500
.loop:
    in a,(c) : rra : inc hl
    ds 54,0
    jr c,.loop
.low:
    in a,(c) : rra : inc hl
    ds 54,0
    jr nc,.low
    dec hl
    ld (ix+0),l : ld (ix+1),h : inc ix : inc ix
    ret
heading: db "Z8   PERIODS IN LINES HEX   BEFORE AND AFTER",0
labels: db "MISS R6 40  ",0,"HIT  R6 39  ",0,"WRAP R6 00  ",0
