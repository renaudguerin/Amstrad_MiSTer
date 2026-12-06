; B20 channel0 INT against a real CPU DCSR W1C write, 64 phases.
        org 0x3000
DCSR equ 0x6C0F
PRI equ 0x6800
IVR equ 0x6805
RESULT equ 0x8100
STATUS equ 0x8030
ROW equ 0x8061
entry:
        di : ld sp,0xBFF0
        ld bc,0x7FC0 : out (c),c
        ld bc,0x7F8E : out (c),c
        ld bc,0xF782 : out (c),c
        ld bc,0xF600 : out (c),c
        ld bc,0xBC00 : ld hl,unlock_seq : ld e,17
.unlock: ld a,(hl) : out (c),a : inc hl : dec e : jr nz,.unlock
        ld bc,0x7F00 : ld a,0xB8 : out (c),a
        ld a,0x8E : out (c),a
        xor a : ld (STATUS),a : ld (ROW),a
        ld bc,0x7F00 : out (c),c : ld a,0x54 : out (c),a
        inc c : out (c),c : ld a,0x4B : out (c),a
        ld c,0x10 : out (c),c : ld a,0x54 : out (c),a
        ld hl,crtc_normal : call crtc_table
        ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF : ld (hl),0 : ldir
        ld hl,busy_text : call print_block
        ld hl,0x2000 : ld (hl),0 : inc hl : ld (hl),0x40
        ld hl,0x2000 : ld de,0x2002 : ld bc,0x0FFE : ldir
        ld hl,0x1003 : ld (0x2000),hl
        ld hl,0x4010 : ld (0x2002),hl
        ld hl,0x4020 : ld (0x2004),hl
        ld ix,RESULT : ld iy,cases : ld b,64
.measure:
        push bc : call trial
        ld de,3 : add ix,de
        inc iy : inc iy : inc iy
        ld a,(ROW) : inc a : ld (ROW),a
        pop bc : djnz .measure
        ld a,0x70 : ld (DCSR),a
        ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF : ld (hl),0 : ldir
        ld hl,result_text : call print_block
        ld ix,RESULT : ld iy,cases : ld de,0xC000+5*80+2 : ld b,16
.draw_row:
        push bc : push de
        ld a,(iy+0) : call hex_byte
        pop de : push de : ld hl,7 : add hl,de : ex de,hl
        ld b,4
.draw_group:
        ld c,3
.draw_byte:
        ld a,(ix+0) : call hex_byte : inc ix
        inc de : inc de : inc de : dec c : jr nz,.draw_byte
        inc de : inc de : inc de
        djnz .draw_group
        ld bc,12 : add iy,bc
        pop de : ld hl,80 : add hl,de : ex de,hl
        pop bc : djnz .draw_row
        ld a,0xA5 : ld (STATUS),a
finish: halt : jr finish
trial:
        xor a : ld (ix+0),a : ld (ix+1),a : ld (ix+2),a
        ld a,0x70 : ld (DCSR),a
        ld a,200 : ld (PRI),a
        ld a,0xA1 : ld (IVR),a
        ld de,0x2000 : ld (0x6C00),de
        xor a : ld (0x6C02),a
        ld l,(iy+1) : ld h,(iy+2)
        call sync_vsync
        jr nc,.synced
        ld (ix+2),1 : ret
.synced:
        ld b,8
.phase: djnz .phase
        ld a,1 : ld (DCSR),a
        ld b,(iy+0)
.delay: djnz .delay
        jp (hl)
fine3:  nop
fine2:  nop
fine1:  nop
fine0:  jp .hit
.hit:
        ld a,(DCSR) : ld (ix+0),a
        ld a,0x41
w1c_write:
        ld (DCSR),a
        ld b,64
.settle: djnz .settle
        ld a,(DCSR) : ld (ix+1),a
        ld a,0x70 : ld (DCSR),a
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
        db 40 : dw fine0
        db 40 : dw fine1
        db 40 : dw fine2
        db 40 : dw fine3
        db 41 : dw fine0
        db 41 : dw fine1
        db 41 : dw fine2
        db 41 : dw fine3
        db 42 : dw fine0
        db 42 : dw fine1
        db 42 : dw fine2
        db 42 : dw fine3
        db 43 : dw fine0
        db 43 : dw fine1
        db 43 : dw fine2
        db 43 : dw fine3
        db 44 : dw fine0
        db 44 : dw fine1
        db 44 : dw fine2
        db 44 : dw fine3
        db 45 : dw fine0
        db 45 : dw fine1
        db 45 : dw fine2
        db 45 : dw fine3
        db 46 : dw fine0
        db 46 : dw fine1
        db 46 : dw fine2
        db 46 : dw fine3
        db 47 : dw fine0
        db 47 : dw fine1
        db 47 : dw fine2
        db 47 : dw fine3
        db 48 : dw fine0
        db 48 : dw fine1
        db 48 : dw fine2
        db 48 : dw fine3
        db 49 : dw fine0
        db 49 : dw fine1
        db 49 : dw fine2
        db 49 : dw fine3
        db 50 : dw fine0
        db 50 : dw fine1
        db 50 : dw fine2
        db 50 : dw fine3
        db 51 : dw fine0
        db 51 : dw fine1
        db 51 : dw fine2
        db 51 : dw fine3
        db 52 : dw fine0
        db 52 : dw fine1
        db 52 : dw fine2
        db 52 : dw fine3
        db 53 : dw fine0
        db 53 : dw fine1
        db 53 : dw fine2
        db 53 : dw fine3
        db 54 : dw fine0
        db 54 : dw fine1
        db 54 : dw fine2
        db 54 : dw fine3
        db 55 : dw fine0
        db 55 : dw fine1
        db 55 : dw fine2
        db 55 : dw fine3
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
        dw 0xC052 : db "B20 DCSR COLLISION SCAN - WAIT",0
        dw 0
result_text:
        dw 0xC052 : db "B20 DCSR W1C - RECORD RAW HEX",0
        dw 0xC0A2 : db "DELAY   F0 PRE POST ER   F1   F2   F3",0
        dw 0xC0F2 : db "PAUSE 3 THEN INT THEN STOP  W1C 41",0
        dw 0xC6E2 : db "ER 00 OK  HEX DELAY AND FINE NOPS",0
        dw 0
        include "font.inc"
        assert $ < 0x4000
