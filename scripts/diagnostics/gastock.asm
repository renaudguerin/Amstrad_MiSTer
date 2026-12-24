; GASTOCK, photographed on a CPC 464 and a CPC 664 (CRTC 0) and a CPC 6128 (CRTC 1)
; on 24 December 2026. Built by gastock.py. 64 KiB, load and run at &1000. One steady
; screen in Mode 2, replayed by sim/classic_gastock_test.cpp.
;
; It shows where the picture returns when INI or OUT (C),r to R3 cuts an HSYNC,
; with the Gate Array's own sync closed or open (GA-BLANK-RELEASE).
;
; Every line has one long HSYNC. It opens at C0=46 (C3=0), runs past C3=15 into
; the next line and is cut at C0=13 by writing &xF to R3 on the second C3=15.
;   SHUT  one pulse. The Gate Array closed its sync after 6 us, long before.
;   OPEN  R3 and R2 match at C0=9 (C3=11), and R3 changes there. The CRTC ends
;         the pulse and starts another without clearing C3 (ACCC 15.3.3-4). The
;         Gate Array counts again, so its sync is open from C0=11 to the cut.
; SHUT and OPEN run the same instructions. Two immediate operands differ.
;   INI   the CPU reads &BD03. The CRTC cannot see RD and stores the bus.
;   OUT   OUT (C),A with A=&FF, its I/O in the same microsecond.
;
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND 4.0), French v1.11, 4.4.2 p.25, 14.5 pp.136-142 and
; 15.3 pp.150-152.
    org $1000
    di
    ld sp,$bff0
    im 1
    ld bc,$fa7e     ; disc motor off
    xor a
    out (c),a
    ld bc,$7f8e     ; ROMs off, Mode 2
    out (c),c
    ld c,$c0
    out (c),c
    ld bc,$f782     ; PPI port B in, for VSYNC
    out (c),c
    ld a,$c3
    ld ($38),a
    ld hl,raster
    ld ($39),hl

    ld bc,$bc00
    ld hl,geometry
register:
    out (c),c
    inc b
    ld a,(hl)
    out (c),a
    dec b
    inc hl
    inc c
    ld a,c
    cp 14
    jr nz,register

    ld bc,$7f00
    ld hl,palette
colour:
    out (c),c
    ld a,(hl)
    out (c),a
    inc hl
    inc c
    ld a,c
    cp 17
    jr nz,colour
    ld hl,bitmap
    ld de,$c000
    ld bc,$4000
    ldir

; What does the CRTC store when INI reads &BD03? R15 can be read back.
; Top line: 5A and A5 as written by OUT, then the AND and the OR of 256 values
; left by INI, each over a fresh 5A.
    ld bc,$bc0f
    out (c),c
    ld a,$5a
    call r15
    ld de,$c000+8
    call hex
    ld a,$a5
    call r15
    call hex
    ld hl,$ff00     ; H = AND, L = OR
    ld a,0
trial:
    push af
    ld a,$5a
    call r15
    ld bc,$bd03
    push hl
    ld hl,$0a00
    ini
    pop hl
    ld b,$bf
    in a,(c)
    ld c,a
    and h
    ld h,a
    ld a,c
    or l
    ld l,a
    pop af
    dec a
    jr nz,trial
    push hl
    ld de,$c000+20
    ld a,h
    call hex
    ld a,l
    call hex
    ld bc,$bd00     ; R15 back to 0
    out (c),c
    pop hl
    ld a,h
    and 15
    cp 15
    jr z,lock
    ld bc,$bc06     ; no &F: the cut would miss. Keep the header line only
    out (c),c
    ld bc,$bd02
    out (c),c
stop:
    jr stop

r15:                ; A to R15 by OUT, back in A
    ld b,$bd
    out (c),a
    ld b,$bf
    in a,(c)
    ret

hex:                ; A at DE, one byte per digit on lines 0-7, then a space
    push hl
    push af
    rrca
    rrca
    rrca
    rrca
    call digit
    pop af
    call digit
    inc de
    pop hl
    ret
digit:
    and 15
    ld l,a
    ld h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld bc,digits
    add hl,bc
    push de
    ld b,8
.row:
    ld a,(hl)
    ld (de),a
    inc hl
    ld a,d
    add a,8
    ld d,a
    djnz .row
    pop de
    inc de
    ret

; HALT gives every frame the same interrupt phase.
lock:
    ld sp,$bff0
    ld b,$f5
.low:
    in a,(c)
    rra
    jr c,.low
.high:
    in a,(c)
    rra
    jr nc,.high
    ld bc,$7f9e
    out (c),c
    ei
    halt
    jp lock

; One line of 64 us from C0=7. Entry: BC=&BD03 with R3 selected, D=2, E=46,
; H=10, A=&FF, BC'=&7Fxx, E'=&8E. The comments give the last C0 of each step and
; the C0 at which a register changes. The operands after CUT belong to the next line.
NONE=0
INI_=1
OUT_=2
    macro line cut,nextr2,nextr3,nextmode
    if cut = NONE
    ds 8,0          ; 14
    dec b           ; 15
    else
    out (c),h       ; 10  R3=10 at C0=9
    if cut = INI_
    ini             ; 15  R3=&FF at C0=13, B becomes &BC
    else
    out (c),a       ; 14  R3=&FF at C0=13
    dec b           ; 15
    endif
    endif
    out (c),d       ; 19  select R2
    inc b
    out (c),e       ; 24  R2=46 at C0=23
    exx
    out (c),e       ; 29  request Mode 2
    exx
    ld a,nextr2     ; 32
    ds 12,0         ; 44
    out (c),a       ; 48  R2 at C0=47, inside the pulse
    dec b
    out (c),c       ; 53  select R3
    inc b
    ld a,nextr3     ; 56
    out (c),a       ; 60  R3 at C0=59, C3=13
    exx
    ld d,nextmode   ; 63
    out (c),d       ;  3  mode request at C0=2
    exx
    ld a,$ff        ;  6
    endm

raster:
    di
    ds 1134,0       ; puts the first line of the raster at C0=7
    ld b,$7f
    ld e,$8e
    exx
    ld bc,$bc03
    out (c),c
    inc b
    ld de,$022e
    ld hl,$0a00
    include "rasters.inc"
    jp lock
geometry:
    db 63,40,46,$8e,38,0,25,30,0,7,0,0,$30,0
palette:            ; 0 dark blue, 1 white, 2 red, 3 yellow, border black
    db $44,$4b,$4c,$4a,$44,$44,$44,$44,$44,$44,$44,$44,$44,$44,$44,$44,$54
digits:
    incbin "digits.bin"
bitmap:
    incbin "plate.bin"
    assert $ < $bff0
