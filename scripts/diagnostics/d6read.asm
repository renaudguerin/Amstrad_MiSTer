; D6READ V1. Single-bank Plus CPR. PA8 boot and glyph routines adapted from
; scripts/diagnostics/pa8_dma_aperture.asm. No interrupts, firmware or DMA.
; Results A000..A22F = 14 rows x 8 trials x 5 bytes. BF01=80 after drawing.
            org 0
            db "RIFF" : dd 16396 : db "AMS!cb00" : dd 16384
            org 0x8000 ; fileorg-ok, bank zero copied to RAM
boot:       di
            ld sp,0xBFF0
            ld bc,0x7F00
            ld a,0xC0 : out (c),a
            ld a,0x8A : out (c),a
            ld hl,0 : ld de,0x8000 : ld bc,end_code-0x8000
            ldir
            jp start
start:      ld bc,0x7F00 : ld a,0x8E : out (c),a
            xor a : ld (0xBF01),a
            ld hl,crtc : call crtc_table
            call measure
            ; Restore idle PPI and selector, then draw after all reads.
            ld bc,0xF600 : out (c),c
            ld bc,0xDF00 : out (c),c
            ld bc,0x7F00
            xor a : out (c),a : ld a,0x54 : out (c),a
            ld a,1 : out (c),a : ld a,0x4B : out (c),a
            ld a,0x10 : out (c),a : ld a,0x44 : out (c),a
            ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
            ld (hl),0 : ldir
            ld hl,labels : call print_block
            call render
            ld hl,done : call print_block
            ld a,0x80 : ld (0xBF01),a
.stop:      halt : jr .stop

; IX points at trial zero. Each changed column sets its own bit in A.
variation:  push ix : pop hl
            ld de,5 : add hl,de
            ld c,0 : ld b,7
.again:     ld e,1
            push ix
.col:       ld a,(ix+0) : cp (hl) : jr z,.same
            ld a,c : or e : ld c,a
.same:      inc hl : inc ix : sla e
            ld a,e : cp 32 : jr nz,.col
            pop ix
            djnz .again
            ld a,c : ret
crtc:       db 0,63,1,40,2,46,3,0x8E,4,38,5,0,6,25,7,30,8,0,9,7,12,0x30,13,0,255
crtc_table: ld a,(hl) : cp 0xFF : ret z
            ld bc,0xBC00 : out (c),a : inc hl
            ld a,(hl) : inc hl
            ld b,0xBD : out (c),a
            jr crtc_table

; ---- Text and glyph helpers (reusing V5 plus_hw_probes format).
print_block:
            ld a,(hl) : cp 0xFF : ret z
            ld c,0 : rra : jr nc,.plain
            ld c,0xFF
.plain:     inc hl
            ld e,(hl) : inc hl : ld d,(hl) : inc hl
.char:      ld a,(hl) : inc hl
            or a : jr z,print_block
            push hl
            call glyph
            pop hl
            inc de
            jr .char

; A = ASCII char, DE = Mode 2 cell address, C = invert mask (0).
glyph:      push de
            sub 32 : ld l,a : ld h,0
            add hl,hl : add hl,hl : add hl,hl
            push bc
            ld bc,font : add hl,bc
            pop bc
            ld b,8
.row:       ld a,(hl) : xor c : ld (de),a : inc hl
            ld a,d : add a,8 : ld d,a
            djnz .row
            pop de
            ret

print_char: ld c,0 : jp glyph

print_hex:  push af
            rrca : rrca : rrca : rrca
            and 0x0F : call print_nibble
            inc de
            pop af
            and 0x0F
print_nibble:
            and 0x0F : cp 10 : jr c,.digit
            add a,'A'-10 : jr .draw
.digit:     add a,'0'
.draw:      ld c,0 : jp glyph

            include "d6read.inc"
end_code:
            assert end_code <= 0xA000
            defs 0xC000-$,0
