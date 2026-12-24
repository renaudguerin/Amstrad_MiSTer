; Page 06 of PAIR.DSK [VID-CTM-TRACK]: a 1 us primary sync pulse on every line
; and two more on each of the 64 lines 79-142. This is the program loop that
; ran on the CPC 6128 (CRTC 1) for IMG_5221, without the screen, the other
; pages and the keyboard. A delay of the same length replaces the key scan.
; sim/classic_pair06_pulses_test.cpp runs it.
;
; Technical information sourced from the "Amstrad CPC CRTC Compendium" by
; Longshot (CC BY-NC-ND 4.0), French v1.11: 14.3-14.4 pp.133-135 (the Gate
; Array shortens HSYNC below R3=6), 14.7.1 p.143 (an R2 write lands in the
; third us of OUT (C),r).
;
; Frame: 312 lines of 64 us, VSYNC at line 240, primary HSYNC at C0=46. "@n" is
; the C0 at which a write lands. R3 never changes during a pulse.
FRAME           equ 312*64
TOP             equ 128             ; loop entry: line 2, C0=0
BAND            equ 79*64+31        ; the first OUT of the band writes @33
LINES           equ 64
PRIMARY         equ 46
EXTRA1          equ 62              ; 16 us after the primary
EXTRA2          equ 11              ; on the next line, 29 us after the primary

        MACRO DELAY n               ; exactly n us; clobbers A, DE, F
        IF (n) < 9
        DUP (n)
        nop
        EDUP
        ELSE
        ld de,((n)-2)/7
        dec de
        ld a,d
        or e
        jr nz,$-3
        DUP ((n)-2)%7
        nop
        EDUP
        ENDIF
        ENDM

        org 0x1000
        di
        ld sp,0x0E00
        ld bc,0x7F8E : out (c),c    ; mode 2, both ROMs off
        ld bc,0x7FC0 : out (c),c
        ld bc,0xF782 : out (c),c    ; PPI port B input
        ld hl,crtc_table
.crtc:  ld a,(hl) : cp 0xFF : jr z,.sync
        ld bc,0xBC00 : out (c),a : inc hl
        ld a,(hl) : inc hl
        ld b,0xBD : out (c),a
        jr .crtc
.sync:  call sync_vbl               ; returns at the VSYNC rise, line 240
        DELAY 4678
        ld bc,0xBC03 : out (c),c    ; R3=3, far from any pulse
        ld a,3 : nop : nop : inc b : out (c),a
        DELAY 42

frame:  DELAY BAND-42-TOP
        ld ix,count
        ld a,LINES : nop : nop : ld (ix+0),a
        ld a,3 : nop : nop : ld c,a
        ld a,EXTRA1 : nop : nop : ld h,a
        ld a,EXTRA2 : nop : nop : ld l,a
        ld de,0x0203                ; register numbers
        ld b,0xBC
        out (c),e                   ; select R3
        inc b
        ld a,3 : nop : nop
band:   out (c),a                   ; R3 = 3        @33
        dec b
        out (c),d                   ; select R2
        inc b
        ld a,PRIMARY
        out (c),a                   ; R2 = 46       @45
        out (c),h                   ; R2 = 62       @49
        dec b
        out (c),e                   ; select R3
        inc b
        out (c),c                   ; R3 = 3        @59
        dec b
        nop : nop
        out (c),d                   ; select R2
        inc b
        out (c),l                   ; R2 = 11       @7 of the next line
        dec b
        dec (ix+0)
        jr z,last
        ld a,3 : nop : nop
        out (c),e                   ; select R3
        inc b
        nop
        jp band
last:   ld a,3 : nop : nop
        out (c),e
        inc b
        nop : nop : nop
        out (c),a                   ; R3 = 3        @33
        dec b
        out (c),d
        inc b
        ld a,PRIMARY
        out (c),a                   ; R2 = 46       @45
        DELAY FRAME+TOP-(BAND+LINES*64+19)
        jp frame

crtc_table:
        db 0,63, 1,40, 2,PRIMARY, 3,6, 4,38, 5,0, 6,29, 7,30, 8,0, 9,7, 0xFF
count:  db 0

; Phase calibrator and wait, as in classic_rfd_aperture.asm.
sync_vbl:
        di
        ld b,0xF5
        ld hl,FRAME-21
        ld de,-11
.on1:   in a,(c) : rra : jr nc,.on1
.off1:  in a,(c) : rra : jr c,.off1
.on2:   in a,(c) : rra : jr nc,.on2
.off2:  add hl,de : in a,(c) : rra : jr c,.off2
        ex de,hl
        call wait_usec
.drift: ld b,0xF5
        in a,(c) : rra : jr c,.aligned
        ld de,FRAME+1-20
        call wait_usec
        jr .drift
.aligned:
        ld de,FRAME-11
        jp wait_usec

wait_usec:
        ld hl,.tail
        ld b,0
        ld a,e : and 7 : ld c,a : sbc hl,bc
        srl d : rr e
        srl d : rr e
        srl d : rr e
        dec de : dec de : dec de : dec de : dec de
        nop
.loop:  dec de : ld a,d : or e : nop : jp nz,.loop
        jp (hl)
        defs 7,0
.tail:  ret
