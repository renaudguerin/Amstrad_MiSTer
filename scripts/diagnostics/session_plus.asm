; CPC 6128 Plus. Technical information sourced from the Amstrad CPC CRTC
; Compendium by Longshot (CC BY-NC-ND), French v1.11 §7.2 pp.39-41,
; §13.6.3 p.125, §16.2.2 p.166. One cold entry per measurement family.
    org 0x8000
    di : ld sp,0xbff0
    ld bc,0x7f8a : out (c),c
    ld hl,unlock-0x8000 : ld bc,0xbc00 : ld e,17
.unlock:
    ld a,(hl) : out (c),a : inc hl : dec e : jr nz,.unlock
    ld hl,0 : ld de,0x8000 : ld bc,0x4000 : ldir
    jp start
unlock: db 255,0,255,0x77,0xb3,0x51,0xa8,0xd4,0x62,0x39,0x9c,0x46,0x2b,0x15,0x8a,0xcd,0xee
    include "session_common.inc"
PRI equ 0x6800
SPLT equ 0x6801
SSA equ 0x6802
    macro reset_irq
    ld bc,0x7f9e : out (c),c
    endm
start:
    ld bc,0x7fb8 : out (c),c
    call init
    xor a : ld (PRI),a : ld (SPLT),a : ld (0x6804),a
    ld (0x6805),a : ld (0xbf01),a
    ld a,0x70 : ld (0x6c0f),a
    ld a,0xc3 : ld (0x38),a : ld hl,handler : ld (0x39),hl
    ld hl,title : ld de,0xc004 : call print
    ld ix,0xb000
    include "trials.inc"
    ld a,0x80 : ld (0xbf01),a
    ld hl,done : ld de,0xc000+23*80+5 : call print
    halt
done: db "DONE   LEFT CONTROL / FIRST RUN       RIGHT REPEAT",0

; Each IRQ records the free-running HL count at entry. The handler
; disables re-entry. The test window closes even with no interrupt.
handler:
    ld (latency),hl
    ld hl,count : inc (hl)
    ret
count: db 0
latency: dw 0
prepare:
    xor a : ld (PRI),a : ld (SPLT),a : ld (count),a
    ld hl,0xffff : ld (latency),hl
    reset_irq
    ret
observe:
    ld hl,0 : ld de,480
    ei
.loop:
    inc hl : dec de : ld a,d : or e : jr nz,.loop
    di
    ld a,(count) : ld (ix+0),a
    ld hl,(latency) : ld (ix+1),h : ld (ix+2),l
    ret

show:
    call normal
    xor a : ld (PRI),a : ld (SPLT),a
    ld de,(screen)
    ld a,(ix+0) : call hex : inc de
    ld a,(ix+1) : call hex
    ld a,(ix+2) : call hex
    ld de,3 : add ix,de
    ret
screen: dw 0
capture:
    ld hl,0xbe00
    ld a,(hl) : ld (ix+0),a : inc hl
    ld a,(hl) : ld (ix+1),a : inc hl
    ld a,(hl) : ld (ix+2),a
    ret
    include "labels.inc"
    assert $ < 0xb000
