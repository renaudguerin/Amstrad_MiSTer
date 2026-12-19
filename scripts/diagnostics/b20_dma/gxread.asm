; GXREAD V1. Cold boot the same CPR on the GX4000 and Plus. No input.
; From the public checkout:
; sjasmplus --inc=scripts/diagnostics/b20_dma --raw=GXREAD.CPR scripts/diagnostics/b20_dma/gxread.asm
; B20 fixture interface: 8030=A5 after drawing, results in 8100-81FF.
        org 0xA000-20
        db "RIFF" : dd 0x400C : db "AMS!cb00" : dd 0x4000
base:   di
        ld sp,0xBFF0
        ld bc,0x7FC0 : out (c),c
        ld bc,0x7F8A : out (c),c
        ld bc,0xBC00 : ld hl,unlock-base : ld e,17
.loop:  ld a,(hl) : out (c),a : inc hl : dec e : jr nz,.loop
        ld bc,0x7FB8 : out (c),c
pri     equ 0x6800
dcsr    equ 0x6C0F
cold    equ 0x8100
pa4     equ 0x8110
        ld a,(dcsr) : ld (cold),a
        xor a : ld (0x8030),a

        ld hl,0 : ld de,base : ld bc,code_end-base : ldir
        jp ram

        ; Execute identical opcodes with the lower ROM mapped, then
        ; from the RAM copy with both ROMs off (V4 screen 29 conditions).
ram:    call read_page-base
        ld hl,pa4 : ld de,0x81C0 : ld bc,0x40 : ldir
        ld bc,0x7F8E : out (c),c
        call read_page
        ld bc,0xF782 : out (c),c
        ld bc,0xF600 : out (c),c
        ld hl,crtc : ld c,0
.crtc:  ld b,0xBC : out (c),c : ld b,0xBD : ld a,(hl) : out (c),a : inc hl
        inc c : ld a,c : cp 14 : jr nz,.crtc
        xor a : ld (0x6805),a
        ld a,128 : ld (pri),a
        ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF : ld (hl),0 : ldir
        ld hl,0 : ld (0x6400),hl : ld (0x6420),hl
        ld hl,0x0FFF : ld (0x6402),hl

        ; Sample ADC7 once per frame. Keep all eight channels as a control.
        ld de,0x8160 : ld b,8
.adc:   push bc : call vsync : pop bc
        ld a,(0x680F) : ld (de),a : inc de : djnz .adc
        ld hl,0x6808 : ld de,0x8150 : ld bc,8 : ldir

        ; Still DI since power-on. Let all channels finish INT then PAUSE
        ; before the alias sweep. Ch0 remains active as ch1 and ch2 join.
        ld hl,0x4010 : ld (0x1000),hl
        ld hl,0x1030 : ld (0x1002),hl
        ld hl,0x4020 : ld (0x1004),hl
        ld hl,0x1000 : ld (0x6C00),hl : ld (0x6C04),hl : ld (0x6C08),hl
        xor a : ld (0x6C02),a : ld (0x6C06),a : ld (0x6C0A),a
        ld de,0x8170
        ld a,0x70 : call aliases
        ld a,1 : call aliases
        ld a,7 : call aliases
        call vsync
        ld a,0x70 : ld (dcsr),a

        ; IM2 tags the actual interrupt source. Keep instructions and
        ; stack at A13=1. A one-instruction window cannot wait for a later IRQ.
        ld hl,dma_isr : ld (0x3004),hl
        ld hl,raster_isr : ld (0x3006),hl
        ld a,0x30 : ld i,a : im 2
        call acknowledge : ld (cold+1),a
        ld hl,0x4030 : ld (0x1000),hl
        ld ix,0x81A0 : ld a,128 : call trial
        ld ix,0x81B0 : xor a : call trial
        ld hl,rows
.row:   ld e,(hl) : inc hl : ld d,(hl) : inc hl
.text:  ld a,(hl) : inc hl : or a : jr z,.data
        call glyph : inc de : jr .text
.data:  ld c,(hl) : inc hl : ld b,(hl) : inc hl
        ld a,b : or c : jr z,done
        push bc : pop ix
        ld b,(hl) : inc hl
        ld a,b : or a : jr z,.row
.byte:  ld a,(ix+0) : rrca : rrca : rrca : rrca : call digit : inc de
        ld a,(ix+0) : call digit : inc de : inc de : inc ix
        djnz .byte
        jr .row
done:   ld a,0xA5 : ld (0x8030),a
        halt : jr done

read_page:
        ; Repeat V4 screen 29, including the unpaged and driven controls.
        ld bc,0x7F00 : ld a,0xA0 : out (c),a
        ld a,0xA5 : ld (0x5000),a
        ld a,0x5A : ld (0x6800),a
        ld a,(0x5000) : ld (pa4+4),a
        ld a,(0x6800) : ld (pa4+5),a
        ld a,0xB8 : out (c),a
        ld a,(0x5000) : ld (pa4),a
        ld a,(0x6800) : ld (pa4+1),a
        ld hl,0x5000 : ld a,(hl) : ld (pa4+2),a
        ld hl,0x6800 : ld a,(hl) : ld (pa4+3),a
        ld a,0xAB : ld (0x4000),a
        ld a,(0x4000) : ld (pa4+6),a
        ld a,0x5A : ld (0x6404),a
        ld a,(0x6404) : ld (pa4+7),a

        ; Vary only the final instruction byte for the same address.
        ld ix,0x6800 : ld a,(ix+0) : ld (0x8120),a
        ld ix,0x6800-0x5A : ld a,(ix+0x5A) : ld (0x8121),a
        ld hl,0x6800 : ld de,0x8130 : ld bc,8 : ldir
        ld hl,gaps : ld ix,0x8140 : ld b,(gaps_end-gaps)/2
.gap:   ld e,(hl) : inc hl : ld d,(hl) : inc hl
        ld a,(de) : ld (ix+0),a : inc ix
        djnz .gap
        ret

aliases:
        ld (dcsr),a : call settle
        ld hl,0x6C00 : ld bc,16 : ldir
        ret
settle: ld b,96
.wait:  djnz .wait
        ret
vsync:  ld bc,0xF500
.off:   in a,(c) : rra : jr c,.off
.on:    in a,(c) : rra : jr nc,.on
        ret
trial:  ld (pri),a
        ld bc,0x7F9E : out (c),c
        ld hl,0x1000 : ld (0x6C00),hl
        ld a,1 : ld (dcsr),a : call settle
        ld a,(dcsr) : ld (ix+0),a
        call acknowledge : ld (ix+1),a
        ld a,(dcsr) : ld (ix+2),a
        ; Empty window rules out a leftover IRQ. Wait a frame with DI.
        call acknowledge : ld (ix+3),a
        call vsync
        ld a,(dcsr) : ld (ix+4),a
        call acknowledge : ld (ix+5),a
        ld a,(dcsr) : ld (ix+6),a
        ret
acknowledge:
        ld a,0xEE
        ei : nop : di
        ret
dma_isr:
        ld a,4 : reti
raster_isr:
        ld a,6 : reti

digit:  and 15 : add a,'0' : cp '9'+1 : jr c,glyph : add a,7
glyph:  push hl : push de : push bc
        sub 32 : ld l,a : ld h,0 : add hl,hl : add hl,hl : add hl,hl
        ld bc,font : add hl,bc : ld b,8
.line:  ld a,(hl) : ld (de),a : inc hl : ld a,d : add a,8 : ld d,a
        djnz .line
        pop bc : pop de : pop hl : ret

unlock: db 0xFF,0,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE
crtc:   db 63,40,46,0x8E,38,0,25,30,0,7,0,0,0x30,0
gaps:   dw 0x5000,0x6080,0x6440,0x6810,0x6C10,0x7FFF
gaps_end:
rows:
        dw 0xC004+80*1  : db "GXREAD V1    COLD DCSR AND FIRST VECTOR    ",0 : dw cold : db 2
        dw 0xC004+80*3  : db "ROM PA4 AND CHECKS ",0 : dw 0x81C0 : db 8
        dw 0xC004+80*4  : db "ROM 6800 IX 00 5A  ",0 : dw 0x81D0 : db 2
        dw 0xC004+80*5  : db "ROM 6800-6807 LDIR ",0 : dw 0x81E0 : db 8
        dw 0xC004+80*6  : db "ROM GAPS LD A(DE)  ",0 : dw 0x81F0 : db 6
        dw 0xC004+80*7  : db "RAM PA4 AND CHECKS ",0 : dw pa4 : db 8
        dw 0xC004+80*8  : db "RAM 6800 IX 00 5A  ",0 : dw 0x8120 : db 2
        dw 0xC004+80*9  : db "RAM 6800-6807 LDIR ",0 : dw 0x8130 : db 8
        dw 0xC004+80*10 : db "RAM GAPS LD A(DE)  ",0 : dw 0x8140 : db 6
        dw 0xC004+80*12 : db "ADC 0 TO 7         ",0 : dw 0x8150 : db 8
        dw 0xC004+80*13 : db "ADC7 OVER 8 FRAMES ",0 : dw 0x8160 : db 8
        dw 0xC004+80*15 : db "6C00 TO 6C0F DI    ",0 : dw 0x8170 : db 16
        dw 0xC004+80*16 : db "DMA 0              ",0 : dw 0x8180 : db 16
        dw 0xC004+80*17 : db "DMA 0 1 2          ",0 : dw 0x8190 : db 16
        dw 0xC004+80*18 : db "                   PD DV LO CK DI RV HI",0 : dw 0x81A0 : db 0
        dw 0xC004+80*19 : db "PRI 128            ",0 : dw 0x81A0 : db 7
        dw 0xC004+80*20 : db "52 LINE            ",0 : dw 0x81B0 : db 7
        dw 0xC004+80*23 : db "DONE   PHOTO WHOLE SCREEN AND RECORD MACHINE",0 : dw 0
        include "font.inc"
code_end:
        assert code_end < 0xB000
        ds 0xE000-$,0
