; B20 DCSR observation: two channel-0 trials, no hard-coded result oracle.
        org 0x3000
DCSR   equ 0x6C0F
IVR    equ 0x6805
PRI    equ 0x6800
RESULT equ 0x8000
STATUS equ 0x8030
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
        ; One-shot DMA0 list at 2000: INT|STOP, no PSG side effects.
        ld hl,0x4030 : ld (0x2000),hl
        ld a,0xC3 : ld (0x0038),a : ld hl,isr : ld (0x0039),hl
        im 1
        ld ix,RESULT : xor a : call trial
        ld ix,RESULT+11 : ld a,1 : call trial
        di
        ld hl,result_text : call print_block
        ld ix,RESULT : ld de,0xC000+7*80+11 : ld b,2
.draw_row:
        push bc : push de : ld b,11
.draw_byte:
        ld a,(ix+0) : call hex_byte : inc ix
        inc de : inc de : inc de : djnz .draw_byte
        pop de : ld hl,80 : add hl,de : ex de,hl
        pop bc : djnz .draw_row
        ld a,0xA5 : ld (STATUS),a
finish: halt : jr finish

; A=initial IVR mode. Each trial anchors at rising VS; legal PRI=200 cannot
; arrive until the next frame. Reset legacy GA interrupt state under DI.
trial:
        di : ld (mode),a
        ld (ix+5),0xEE : ld (ix+10),0
        call sync_vsync
        ld a,200 : ld (PRI),a
        ld bc,0x7F9E : out (c),c
        ld a,0x70 : ld (DCSR),a
        ld a,(mode) : or 0xA0 : ld (IVR),a
        ld a,(DCSR) : ld (ix+0),a
        ld a,(mode) : xor 1 : or 0xA0 : ld (IVR),a
        ld a,(DCSR) : ld (ix+1),a
        ld a,(mode) : or 0xA0 : ld (IVR),a
        call launch_dma
        call bounded_wait
        ld a,(DCSR) : ld (ix+2),a
        ld a,(mode) : xor 1 : or 0xA0 : ld (IVR),a
        ld a,(DCSR) : ld (ix+3),a
        ld a,(mode) : or 0xA0 : ld (IVR),a
        ld a,(DCSR) : ld (ix+4),a
        ; Clear GA legacy IRQ again, then offer a single IM1 instruction slot.
        ld bc,0x7F9E : out (c),c
ack_window:
        ei : nop : di
        ld a,(DCSR) : ld (ix+6),a
        ld a,0x40 : ld (DCSR),a
        ld a,(DCSR) : ld (ix+7),a
        call launch_dma
        call bounded_wait
        ld a,(DCSR) : ld (ix+8),a
        ld a,0x40 : ld (DCSR),a
        ld a,(DCSR) : ld (ix+9),a
        ret
launch_dma:
        ld hl,0x2000 : ld (0x6C00),hl
        xor a : ld (0x6C02),a
        ld a,1 : ld (DCSR),a
        ret
bounded_wait:
        ld bc,48
.wait:  dec bc : ld a,b : or c : jr nz,.wait
        ret
sync_vsync:
        ld bc,0xF500
.off:   in a,(c) : rra : jr c,.off
.on:    in a,(c) : rra : jr nc,.on
        ret
isr:
        di : push af
        ld a,(DCSR) : ld (ix+5),a
        inc (ix+10)
        pop af : reti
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
        dw 0xC052 : db "B20 DCSR DMA0 - MEASURING - PLEASE WAIT",0
        dw 0
result_text:
        dw 0xC052 : db "B20 DCSR DMA0 - RECORD ALL HEX VALUES     ",0
        dw 0xC0A2 : db "IVR MODE   BEFORE AND AFTER FLIPS   PENDING UNDER DI",0
        dw 0xC0F2 : db "SINGLE IM1 ACK THEN W1C AND SECOND DMA W1C",0
        dw 0xC1E4 : db "       PRE BF PD PF BK IS PO C1 RE C2 CT",0
        dw 0xC234 : db "AUTO",0
        dw 0xC284 : db "MAN",0
        dw 0xC322 : db "EE = NO ISR ENTRY. CT = ISR COUNT.",0
        dw 0xC372 : db "RECORD SCREEN AND MACHINE ID. RESET TO EXIT.",0
        dw 0
mode: db 0
        include "font.inc"
        assert $ < 0x4000
