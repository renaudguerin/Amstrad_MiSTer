; XENTRY.CPR, GX4000. Late X entry and timing relative to Y (ASIC-SPRITE-ROW).
; Positions in 16 MHz dots. All sprites 4x, opaque in the measured area.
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
    ld hl,0 : ld de,#8000 : ld bc,finish : ldir
    jp ram+#8000
ram:
    ld bc,#7f8e : out (c),c
    ld bc,#bc00 : ld hl,key+#8000 : ld e,17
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
    ; Red paper behind both 64-dot windows, with eight-dot rails.
    ld hl,#c000+10*80+22 : call paper+#8000
    ld hl,#c000+10*80+42 : call paper+#8000
    ld hl,#001 : ld (#6400),hl : ld (#6420),hl : ld (#6426),hl
    ld hl,#0f0 : ld (#6402),hl : ld (#6428),hl
    ld hl,#fff : ld (#6422),hl
    ld hl,#40f : ld (#6424),hl

    ; Each ruler hides four unshared Y lines. The right guard covers
    ; the far wing beyond the test window. No guard touches that window.
    ld de,#4000 : ld c,4
.ruler:
    ld a,2 : ld hl,bars+#8000 : call repeat_row+#8000
    ld a,14 : ld hl,empty+#8000 : call repeat_row+#8000
    dec c : jr nz,.ruler
    ld a,15 : ld hl,guard+#8000 : call repeat_row+#8000
    ld a,1 : ld hl,dark+#8000 : call repeat_row+#8000
    ; The narrow striped column is a fixed copy of Y=80. The two
    ; solid strips show the blue then white of the left X position.
    ld b,15
.key:
    ld hl,legend+#8000 : call alternate+#8000 : djnz .key
    ld a,1 : ld hl,empty+#8000 : call repeat_row+#8000
    ld b,16
.y:
    ld hl,rows+#8000 : call alternate+#8000 : djnz .y
    ld a,16 : ld hl,halves+#8000 : call repeat_row+#8000
    ld hl,coords+#8000 : ld de,#6000 : ld bc,8*8 : ldir

    ; X=344 lasts 5 us (80 dots), X=376 lasts 8 us (128 dots).
    ; Identical Y sequence 3 us later. Y is 160 dots to the left,
    ; so the comparison is in phase on each line (160+48=208).
    ld hl,#6038 : ld d,344-256 : ld e,376-256
    ld bc,#6032 : ld a,80 : ex af,af' : ld a,76
.loop:
    ld (hl),d       ;  0 us  X=344
    ex af,af'
    ld (bc),a       ;  3     Y=80
    ld (hl),e       ;  5     X=376
    ex af,af'
    ld (bc),a       ;  8     Y=76
    jp .loop+#8000  ; 13 us, 1536 loops per 312-line frame

alternate:
    ; Odd countdown selects the first row, even the second.
    bit 0,b : jr nz,.first
    push de : ld de,16 : add hl,de : pop de
.first:
    ld a,1
repeat_row:
    push bc
.copy:
    push hl : ld bc,16 : ldir : pop hl
    dec a : jr nz,.copy
    pop bc : ret
paper:
    ld b,60
.line:
    push hl
    ld c,10
.byte:
    ld (hl),#ff : inc hl : dec c : jr nz,.byte
    pop hl
    ld de,2048 : add hl,de : jr nc,.next
    ld de,#c000+80 : add hl,de
.next:
    djnz .line
    ret

bars:   db 1,1,2,2,1,1,2,2,1,1,2,2,1,1,2,2
empty:  ds 16,0
guard:  db 4,4 : ds 14,3
dark:   ds 16,3
legend: ds 4,1 : ds 4,0 : ds 4,2 : ds 4,1
        ds 4,2 : ds 4,0 : ds 4,2 : ds 4,1
rows:   ds 16,2 : ds 16,1
halves: ds 8,2 : ds 8,1
coords:
    dw 184,72  : db 15,15,15,15
    dw 344,72  : db 15,15,15,15
    dw 184,140 : db 15,15,15,15
    dw 344,140 : db 15,15,15,15
    dw 408,80  : db 15,15,15,15
    dw 264,80  : db 15,15,15,15
    dw 184,80  : db 15,15,15,15
    dw 376,80  : db 15,15,15,15
key: db #ff,0,#ff,#77,#b3,#51,#a8,#d4,#62,#39,#9c,#46,#2b,#15,#8a,#cd,#ee
crtc: db 0,63,1,40,2,51,3,#8c,4,38,5,0,6,25,7,30,8,0,9,7,12,#30,13,0,#ff
finish:
    assert finish < #4000
    defs #4000-finish,0
    ent
