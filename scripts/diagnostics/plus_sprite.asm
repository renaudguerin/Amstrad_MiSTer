; YROW (default) or MAG (define MAG). GX4000 / CPC Plus. Run from RAM with interrupts disabled.
; YROW keeps sprite 0 opaque throughout the overlap of two Y positions.
; A gap exposes the red screen underneath. Sprites 1 and 2 never move.
    db "RIFF"
    dd 16396
    db "AMS!cb00"
    dd 16384
    disp 0
    di
    ld sp,#bff0
    ld bc,#7f8a : out (c),c
    ld bc,#f782 : out (c),c
    ld bc,#f600 : out (c),c
    ld hl,0
    ld de,#8000
    ld bc,finish
    ldir
    jp ram+#8000
ram:
    ld bc,#7f8e : out (c),c
    ld bc,#bc00
    ld hl,key+#8000
    ld e,17
.unlock:
    ld a,(hl) : out (c),a : inc hl : dec e : jr nz,.unlock
    ld bc,#7fb8 : out (c),c
    ld bc,#7f8e : out (c),c
    ld hl,crtc+#8000
.crtc:
    ld a,(hl) : cp #ff : jr z,.ready
    ld bc,#bc00 : out (c),a : inc hl
    ld a,(hl) : inc hl
    ld b,#bd : out (c),a
    jr .crtc
.ready:
    xor a
    ld (#6800),a : ld (#6801),a : ld (#6802),a : ld (#6803),a : ld (#6804),a
    ld (#6c0f),a
    ld hl,#6004 : ld de,8 : ld b,16
.off:
    ld (hl),a : add hl,de : djnz .off
    ld hl,#c000 : ld de,#c001 : ld bc,#3fff
    ld (hl),0 : ldir
    IFDEF MAG
    ; Top group changes height, bottom changes width. Only the common
    ; area is backed in red, plus an eight-dot margin on both sides.
    ld hl,#c000+3*80+35 : ld b,32 : ld c,10 : call rails+#8000
    ld hl,#c000+14*80+35 : ld b,64 : ld c,6 : call rails+#8000
    jr palette
rails:
    ELSE
    ; Mode 2, x=280..359, y=70..129. Two red rails eight dots wide.
    ld hl,#c000+8*80+35+6*2048
    ld b,60
    ENDIF
.line:
    push bc : push hl
    IFDEF MAG
    ld b,c
    ELSE
    ld b,10
    ENDIF
.byte:
    ld (hl),#ff : inc hl : djnz .byte
    pop hl
    ld de,2048 : add hl,de : jr nc,.next
    ld de,#c000+80 : add hl,de
.next:
    pop bc : djnz .line
    IFDEF MAG
    ret
palette:
    ENDIF
    ld hl,#001 : ld (#6400),hl : ld (#6420),hl
    ld hl,#0f0 : ld (#6402),hl
    ld hl,#fff : ld (#6422),hl
    ld hl,#40f : ld (#6424),hl
    ld hl,#4000
    IFDEF MAG
    ; Source indices 1 and 2 have opposite colours to 2 and 4, etc.
    ; After the first two dots/lines the controls disagree everywhere
    ; in the overlap. This makes a latched scale easy to spot.
    ld d,3
.vertical:
    ld ix,bands+#8000
    ld c,16
.row:
    ld a,(ix+0) : inc ix
    ld b,16
.fill:
    ld (hl),a : inc hl : djnz .fill
    dec c : jr nz,.row
    dec d : jr nz,.vertical
    ld a,48
.horizontal:
    push hl : pop de
    ld hl,bands+#8000 : ld bc,16 : ldir
    ex de,hl
    dec a : jr nz,.horizontal
    ld hl,coords+#8000 : ld de,#6000 : ld bc,48 : ldir
    ; Sprite 0 toggles Y scale, sprite 3 toggles X scale.
    ; 4 stores at 2 us, 2 exchanges at 1 us, 3 us jump = 13 us.
    ld hl,#6004 : ld de,#601c
    ld bc,#0f0e
    ld a,#0b : ex af,af' : ld a,#0f
.loop:
    ld (hl),b
    ld (de),a
    ex af,af'
    ld (hl),c
    ld (de),a
    ex af,af'
    jp .loop+#8000
bands: db 1,2,1,1,2,2,2,2,1,1,1,1,1,1,1,1
coords:
    dw 288,24  : db 15,15,15,15
    dw 192,24  : db 14,14,14,14
    dw 384,24  : db 15,15,15,15
    dw 288,112 : db 15,15,15,15
    dw 192,112 : db 11,11,11,11
    dw 384,112 : db 15,15,15,15
    ELSE
    ld c,24
.pair:
    ld b,16
.white:
    ld (hl),1 : inc hl : djnz .white
    ld b,16
.blue:
    ld (hl),2 : inc hl : djnz .blue
    dec c : jr nz,.pair
    ld hl,coords+#8000 : ld de,#6000 : ld bc,24 : ldir
    ; Four writes in 13 us (2+1+2+1+2+2+3) at stock speed. A 64 us
    ; line shifts the pattern by one character. 312 lines = 768 loops.
    ld hl,#6002
    ld d,66
    ld e,70
.loop:
    ld (hl),d
    nop
    ld (hl),e
    nop
    ld (hl),d
    ld (hl),e
    jp .loop+#8000
coords:
    dw 288,66 : db 15,15,15,15
    dw 192,66 : db 15,15,15,15
    dw 384,70 : db 15,15,15,15
    ENDIF
key: db #ff,0,#ff,#77,#b3,#51,#a8,#d4,#62,#39,#9c,#46,#2b,#15,#8a,#cd,#ee
crtc: db 0,63,1,40,2,51,3,#8c,4,38,5,0,6,25,7,30,8,0,9,7,12,#30,13,0,#ff
finish:
    assert finish < #4000
    defs #4000-finish,0
    ent
