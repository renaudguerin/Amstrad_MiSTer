; B20 PAUSE/PPR observation with matched VS anchored launches.
        org 0x3000
DCSR    equ 0x6C0F
IVR     equ 0x6805
PRI     equ 0x6800
PPR0    equ 0x6C02
PPR1    equ 0x6C06
RESULT  equ 0x8000
STATUS  equ 0x8030
SCRATCH equ 0x8040
entry:
        di
        ld sp,0xBFF0
        ld bc,0x7FC0 : out (c),c
        ld bc,0x7F8E : out (c),c
        ld bc,0xF782 : out (c),c
        ld bc,0xF600 : out (c),c
        ld bc,0xBC00 : ld hl,unlock_seq : ld e,17
.unlock:
        ld a,(hl) : out (c),a : inc hl : dec e : jr nz,.unlock
        ld bc,0x7F00 : ld a,0xB8 : out (c),a
        ld a,0x8E : out (c),a
        xor a : ld (STATUS),a
        ld bc,0x7F00 : out (c),c : ld a,0x54 : out (c),a
        inc c : out (c),c : ld a,0x4B : out (c),a
        ld c,0x10 : out (c),c : ld a,0x54 : out (c),a
        ld hl,crtc_normal : call crtc_table
        ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF : ld (hl),0 : ldir
        ld hl,busy_text : call print_block
        ; All potential fall-through words are harmless 4000 control NOPs.
        ld hl,0x2000 : ld (hl),0 : inc hl : ld (hl),0x40
        ld hl,0x2000 : ld de,0x2002 : ld bc,0x0FFE : ldir
        ld hl,lists : ld de,0x2000 : ld bc,128 : ldir
        ld ix,RESULT : ld iy,cases
        ld b,8
.measure:
        push bc
        call trial
        ld de,6 : add ix,de
        inc iy : inc iy : inc iy
        pop bc : djnz .measure
        ld a,0x70 : ld (DCSR),a
        ld hl,result_text : call print_block
        ld ix,RESULT : ld de,0xC000+7*80+20 : ld b,8
.draw_row:
        push bc : push de : ld b,6
.draw_byte:
        ld a,(ix+0) : call hex_byte : inc ix
        inc de : inc de : inc de : djnz .draw_byte
        pop de : ld hl,80 : add hl,de : ex de,hl
        pop bc : djnz .draw_row
        ld a,0xA5 : ld (STATUS),a
finish: halt : jr finish

 ; Each row: error, pre-enable DCSR, armed DCSR, stopped DCSR, poll hi,lo.
trial:
        xor a
        ld (ix+0),a : ld (ix+1),a : ld (ix+2),a
        ld (ix+3),a : ld (ix+4),a : ld (ix+5),a
        ld a,0x70 : ld (DCSR),a
        ld a,200 : ld (PRI),a
        ld a,0xA1 : ld (IVR),a
        ld l,(iy+0) : ld h,(iy+1) : ld (0x6C00),hl
        ld a,(iy+2) : ld (PPR0),a
        call sync_vsync
        jr nc,.synced
        ld (ix+0),1 : ret
.synced:
        ; Center the launch after the VS/HS boundary before sampling DCSR.
        ld b,8
.phase_delay:
        djnz .phase_delay
        ld a,(DCSR) : ld (ix+1),a
        bit 0,a : jr z,.idle
        ld (ix+0),2 : ret
.idle:
        ld de,0
        ld a,1 : ld (DCSR),a
        ld a,(DCSR) : ld (ix+2),a
.poll:
        ld a,(DCSR)
        bit 0,a : jr z,.stopped
        inc de
        bit 2,d : jr z,.poll
        ld (ix+0),3 : ld (ix+3),a
        ld a,0x70 : ld (DCSR),a ; timeout immediately disarms DMA
        ret
.stopped:
        ld (ix+3),a
        ld (ix+4),d : ld (ix+5),e
        ret

sync_vsync:
        ld bc,0xF500 : ld de,0x1000
.off:
        in a,(c) : rra : jr nc,.low
        dec de : ld a,d : or e : jr nz,.off
        scf : ret
.low:
        ld de,0x1000
.on:
        in a,(c) : rra : jr c,.high
        dec de : ld a,d : or e : jr nz,.on
        scf : ret
.high:
        or a : ret

cases:
        dw 0x2000 : db 0x00
        dw 0x2010 : db 0x00
        dw 0x2020 : db 0x00
        dw 0x2030 : db 0x00
        dw 0x2040 : db 0x07
        dw 0x2050 : db 0x07
        dw 0x2060 : db 0x07
        dw 0x2070 : db 0x07
; First word is either 4000 NOP or 1000/1001/1003 PAUSE; followed by 4030.
lists:
        dw 0x4000,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
        dw 0x1000,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
        dw 0x1001,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
        dw 0x1003,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
        dw 0x4000,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
        dw 0x1000,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
        dw 0x1001,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
        dw 0x1003,0x4030,0x4000,0x4000,0x4000,0x4000,0x4000,0x4000
hex_byte:
        push af : rrca : rrca : rrca : rrca : and 15 : call hex_digit
        inc de : pop af : and 15 : call hex_digit : dec de : ret
hex_digit:
        add a,'0' : cp '9'+1 : jr c,.draw : add a,7
.draw:  jp glyph
crtc_table:
        ld a,(hl) : cp 0xFF : ret z
        ld bc,0xBC00 : out (c),a : inc hl
        ld a,(hl) : inc hl : ld b,0xBD : out (c),a
        jr crtc_table
print_block:
        ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld a,d : or e : ret z
.char:  ld a,(hl) : inc hl : or a : jr z,print_block
        push hl : call glyph : pop hl : inc de : jr .char
glyph:
        push bc : push de
        sub 32 : ld l,a : ld h,0 : add hl,hl : add hl,hl : add hl,hl
        ld bc,font : add hl,bc : ld b,8
.row:   ld a,(hl) : ld (de),a : inc hl
        ld a,d : add a,8 : ld d,a : djnz .row
        pop de : pop bc : ret
crtc_normal:
        db 0,63,1,40,2,46,3,0x8E,4,38,5,0,6,25,7,30,8,0,9,7,12,0x30,13,0,0xFF
unlock_seq:
        db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE
busy_text:
        dw 0xC052 : db "B20 DMA PAUSE - MEASURING - WAIT",0
        dw 0
result_text:
        dw 0xC052 : db "B20 DMA PAUSE - RECORD RAW HEX         ",0
        dw 0xC0A2 : db "PPR0 REGISTER VALUES 00 AND 07",0
        dw 0xC0F2 : db "COMPARE RAW COUNTS WITHIN THIS MACHINE",0
        dw 0xC1F4 : db "ER PR AR ST HI LO",0
        dw 0xC232 : db "00 NOP",0
        dw 0xC282 : db "00 PAUSE 0",0
        dw 0xC2D2 : db "00 PAUSE 1",0
        dw 0xC322 : db "00 PAUSE 3",0
        dw 0xC372 : db "07 NOP",0
        dw 0xC3C2 : db "07 PAUSE 0",0
        dw 0xC412 : db "07 PAUSE 1",0
        dw 0xC462 : db "07 PAUSE 3",0
        dw 0xC502 : db "ER 00 OK  PR PRE  AR ARMED  ST STOP",0
        dw 0xC552 : db "HI LO POLLS  RESET TO EXIT",0
        dw 0
        include "font.inc"
        assert $ < 0x4000
