; Run from RAM on the 464 Plus so cartridge WAIT cannot mask a CPU
; fetch immediately after a SAR write. Leave the motor on long enough
; for the player to start. The write loop then sweeps the DMA aperture.
    org 0
    di
    ld sp,0xbff0
    ld bc,0x7f8a : out (c),c
    ld bc,0xf782 : out (c),c
    ld bc,0xf610 : out (c),c
    ld hl,0
    ld de,0x8000
    ld bc,512
    ldir
    jp ram+0x8000
ram:
    ld bc,0x7f8e : out (c),c
    ld bc,0xbc00
    ld hl,unlock_seq+0x8000
    ld e,17
.unlock:
    ld a,(hl) : out (c),a : inc hl : dec e : jr nz,.unlock
    ld bc,0x7fb8 : out (c),c
    ld bc,0x7f8e : out (c),c
    ld hl,crtc+0x8000
.crtc:
    ld a,(hl) : cp 0xff : jr z,.ready
    ld bc,0xbc00 : out (c),a : inc hl
    ld a,(hl) : inc hl
    ld b,0xbd : out (c),a
    jr .crtc
.ready:
    ; DMA0 lists at 1000 (NOP) and 1020 (INT)
    ld hl,0x4000
    ld (0x1000),hl
    ld (0x1002),hl
    ld hl,0x4010
    ld (0x1020),hl
    ld (0x1022),hl
    ld hl,0x1000
    ld (0x6c00),hl
    ld de,8500
.wait:
    dec de : ld a,d : or e : jr nz,.wait
    ld bc,0xf600 : out (c),c
    ld a,1 : ld (0x6c0f),a
    ld hl,0x6c00 : ld a,0x20 : ld b,0
.loop:
    ld (hl),a
    ld (hl),b
    jr .loop
unlock_seq: db 0xFF,0x00,0xFF,0x77,0xB3,0x51,0xA8,0xD4,0x62,0x39,0x9C,0x46,0x2B,0x15,0x8A,0xCD,0xEE
crtc: db 0,63, 1,40, 2,51, 3,0x8C, 4,38, 5,0, 6,25, 7,30, 8,0, 9,7, 12,0x30, 13,0, 0xFF
