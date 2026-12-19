; Technical information sourced from the Amstrad CPC CRTC Compendium
; by Longshot (CC BY-NC-ND), French v1.11 §7.2 pp.39-41.
; CPC 4 MHz, normal WAIT. Count characters from the first opcode.
    macro crtc index,value
    ld bc,0xbc00 + index : out (c),c
    ld bc,0xbd00 + value : out (c),c
    endm

    macro delay ticks
    assert (ticks)>=0
    if (ticks)>=56
    ld de,(ticks)-8 : call wait_us
    else
    ds (ticks),0
    endif
    endm

    macro sample addr
    ld bc,0xf500 : in a,(c) : and 1 : ld (addr),a
    endm

init:
    di
    im 1
    ld bc,0x7f8e : out (c),c
    ld bc,0xf782 : out (c),c
    ld bc,0x7f10 : out (c),c : ld a,0x54 : out (c),a
    ld c,0 : out (c),c : out (c),a
    inc c : out (c),c : ld a,0x4b : out (c),a
    ld hl,0xc000 : ld de,0xc001 : ld bc,0x3fff
    ld (hl),0 : ldir
normal:
    ld hl,geometry
    ld bc,0xbc00
.reg:
    out (c),c : inc b : ld a,(hl) : out (c),a
    dec b : inc hl : inc c : ld a,c : cp 14 : jr nz,.reg
    ret
geometry: db 63,40,46,0x8e,38,0,25,30,0,7,0,0,0x30,0

; After the coarse edge lock, walk IN forward one us per frame.
sync:
    ld b,0xf5
    ld hl,19968-21 : ld de,-11
.on1: in a,(c) : rra : jr nc,.on1
.off1: in a,(c) : rra : jr c,.off1
.on2: in a,(c) : rra : jr nc,.on2
.off2: add hl,de : in a,(c) : rra : jr c,.off2
    ex de,hl : call wait_us
.drift: ld b,0xf5 : in a,(c) : rra : jr c,.aligned
    ld de,19969-20 : call wait_us
    jr .drift
.aligned: ld de,19968-11
wait_us:
    ld hl,.tail : ld b,0 : ld a,e : and 7 : ld c,a : sbc hl,bc
    dup 3
    srl d : rr e
    edup
    dec de : dec de : dec de : dec de : dec de : nop
.loop: dec de : ld a,d : or e : nop : jp nz,.loop
    jp (hl)
    ds 7,0
.tail: ret

rising:
    ld b,0xf5
.low: in a,(c) : rra : jr c,.low
.high: in a,(c) : rra : jr nc,.high
    ret

print:
    ld a,(hl) : inc hl : or a : ret z
    push hl : call glyph : pop hl : jr print
hex:
    push af : rrca : rrca : rrca : rrca : call digit : pop af
digit:
    and 15 : add a,'0' : cp '9'+1 : jr c,glyph
    add a,7
glyph:
    push bc : push de : sub 32 : ld l,a : ld h,0
    add hl,hl : add hl,hl : add hl,hl
    ld bc,font : add hl,bc : ld b,8
.row: ld a,(hl) : ld (de),a : inc hl
    ld a,d : add a,8 : ld d,a : djnz .row
    pop de : inc de : pop bc : ret
font:
    include "session_font.inc"
