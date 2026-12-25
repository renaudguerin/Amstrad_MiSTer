; XMOVE.CPR, GX4000. Direct boot and palette follow scripts/diagnostics/plus_sprite.asm.
; Three live registers in one stationary pattern. All coordinates in 16 MHz dots and lines.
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
    ; Mode 2. Red behind the 56 always-covered dots only. The wings
    ; stay dark when uncovered. Separate red rails outside the union.
    ld hl,#c000+3*80+34 : ld b,64 : ld c,11 : ld de,upper+#8000 : call paper+#8000
    ld hl,#c000+15*80+29 : ld b,64 : ld c,22 : ld de,lower+#8000 : call paper+#8000
    ld hl,#001 : ld (#6400),hl : ld (#6420),hl : ld (#6426),hl
    ld hl,#0f0 : ld (#6402),hl
    ld hl,#fff : ld (#6422),hl
    ld hl,#40f : ld (#6424),hl

    ; Sprites 0..2 use eight-dot bars. Two fixed rulers (3,4) use
    ; the same bars over an opaque dark mask above the lower pair.
    ld de,#4000 : ld a,48 : call bars+#8000
    ld a,2
.ruler:
    push af
    ld b,12*16
.dark:
    ld a,3 : ld (de),a : inc de : djnz .dark
    ld a,4 : call bars+#8000
    pop af : dec a : jr nz,.ruler
    ; 5,6 have one colour per source row. Sprite 3 hides the extra
    ; 32 lines above the left panel when sprite 5 moves up.
    ld hl,rows+#8000 : ld c,32
.row:
    ld a,(hl) : inc hl : ld b,16
.fill:
    ld (de),a : inc de : djnz .fill
    dec c : jr nz,.row
    ld hl,coords+#8000 : ld de,#6000 : ld bc,7*8 : ldir

    ; Y and M use the same two-microsecond indirect store timing.
    ; Both M stores fall 6 us (96 dots) after Y, exactly the panel spacing.
    ld hl,#6034 : ld bc,#0f0e : exx
    ld hl,#6000 : ld d,280-256 : ld e,288-256
    ld bc,#602a : ld a,88 : ex af,af' : ld a,120
.loop:
    ld (bc),a       ;  0 us Y=120
    ex af,af'
    ld (hl),d       ;  3    X=280
    exx
    ld (hl),b       ;  6    M=4x
    exx
    ld (hl),e       ;  9    X=288
    ld (bc),a       ; 11    Y=88
    ex af,af'
    ld (hl),d       ; 14    X=280
    exx
    ld (hl),c       ; 17    M=2x
    exx
    ld (hl),e       ; 20    X=288
    nop
    jp .loop+#8000  ; 26 us, 768 loops per frame

bars:
    ld hl,stripes+#8000 : ld bc,16 : ldir
    dec a : jr nz,bars
    ret
paper:
    push bc : push de : push hl
    ex de,hl : ld b,0 : ldir
    pop hl
    ld de,2048 : add hl,de : jr nc,.next
    ld de,#c000+80 : add hl,de
.next:
    pop de : pop bc : djnz paper
    ret

upper: db 255,0,255,255,255,255,255,255,255,0,255
lower: db 255 : ds 8,0 : db 255,0,0,255 : ds 8,0 : db 255
stripes: db 1,1,2,2,1,1,2,2,1,1,2,2,1,1,2,2
rows:
    ; Lines 0..31 show matching colours in both panels at equal delay.
    ; The last eight rows of Y repeat the 2x pattern at 4x. Compare
    ; presence only below line 31 (both colours have full blue).
    db 2,2,1,1,2,2,2,2, 2,1,2,2,1,1,1,1
    db 2,2,1,1,2,2,2,2, 1,1,1,1,1,1,1,1
coords:
    dw 288,24  : db 15,15,15,15
    dw 184,24  : db 15,15,15,15
    dw 384,24  : db 15,15,15,15
    dw 240,88  : db 14,14,14,14
    dw 336,88  : db 14,14,14,14
    dw 240,120 : db 15,15,15,15
    dw 336,120 : db 15,15,15,15
key: db #ff,0,#ff,#77,#b3,#51,#a8,#d4,#62,#39,#9c,#46,#2b,#15,#8a,#cd,#ee
crtc: db 0,63,1,40,2,51,3,#8c,4,38,5,0,6,25,7,30,8,0,9,7,12,#30,13,0,#ff
finish:
    assert finish < #4000
    defs #4000-finish,0
    ent
