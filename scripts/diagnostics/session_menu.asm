; Cold-start cartridge selector. Run entirely from 8000h while copying
; the requested 16 KiB upper cartridge page to low RAM. Each test owns
; the machine until reset. Leave the ASIC locked for the payload.
    org 0x8000
    di : ld sp,0xbff0
    ld bc,0x7fc0 : out (c),c
    ld bc,0x7f8a : out (c),c
    ld hl,0 : ld de,0x8000 : ld bc,0x4000 : ldir
    jp menu
    include "session_common.inc"
menu:
    call init
    ld iy,names
    ld de,0xc000+80*4+8
.draw:
    ld l,(iy+0) : ld h,(iy+1)
    ld a,h : or l : jr z,.ready
    inc iy : inc iy
    push de : call print : pop de
    ld hl,80 : add hl,de : ex de,hl
    jr .draw
.ready:
    ld ix,0xc000+80*6+5
    ld a,1
.select:
    ld (bank),a
    ld a,'X' : call mark
.release:
    call rising : call scan : or a : jr nz,.release
.wait:
    call rising : call scan : or a : jr z,.wait
    cp 2 : jr z,.start
    ld a,' ' : call mark
    ld de,80 : add ix,de
    ld a,(bank) : inc a : cp BANKS+1 : jr c,.select
    jr .ready
.start:
    call rising : call scan : or a : jr nz,.start
    ld bc,0x7f86 : out (c),c
    ld a,(bank) : or 0x80 : ld b,0xdf : out (c),a
    ld hl,0xc000 : ld de,0 : ld bc,0x4000 : ldir
    ld bc,0x7f8e : out (c),c
    jp 0
mark:
    push ix : pop de : jp glyph
bank: db 0
scan:
    ld bc,0xf40e : out (c),c
    ld bc,0xf6c0 : out (c),c
    ld bc,0xf600 : out (c),c
    ld bc,0xf792 : out (c),c
    ld bc,0xf645 : out (c),c
    ld b,0xf4 : in a,(c) : cpl : rlca : and 1 : ld d,a
    ld bc,0xf642 : out (c),c
    ld b,0xf4 : in a,(c) : cpl : rrca : and 2 : or d
    ld bc,0xf782 : out (c),c
    ld bc,0xf600 : out (c),c
    ret
    include "names.inc"
