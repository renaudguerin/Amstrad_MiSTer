; Disk 7: what Disk 6 left open on a CPC 6128 with CRTC 1.
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND), French v1.11, sections 13.3, 13.7.1 and 19.8.2.
;
; Build with crtc_probe7.py. The binary must keep the hash in crtc_probe7.sha256: it is
; the one the machine ran. sim/classic_crtc_probe7_test.cpp replays it. RUN"P7 starts it.
DISK   equ 7
PASSES equ 8
    include "crtc_row_probe.inc"

; R8=3 by OUTI on raster `raster` of row 32, or of row 33 if odd_row is 1.
; At character 62 the end of that line is the first one counted in IVM. At 61 it
; is the second. R7 marks the next row. The page tells whether the row ended there.
    macro entry even,r9,raster,odd_row,phase
        parity even
        put 12+8*odd_row,12,7,33+odd_row
        if r9 = 6
            if raster = 7           ; or raster 6 would end the row
                put 23+8*odd_row,20,9,6
            else
                put 17+8*odd_row,20,9,6
            endif
        endif
        held 16+8*odd_row+raster,phase,8,3
        put 17+8*odd_row+raster,20,8,0
        if r9 = 6
            put 17+8*odd_row+raster,40,9,7
        endif
        window 18+8*odd_row+raster
        put 34+8*odd_row,12,7,30
        next_half 122
    endm

; R0=87 by OUTI on the last character of a line, so C0 runs on to 87. R7=marker
; is the row that C4 should enter there: 33 inside the frame, 0 at its end.
; The reads at characters 12 and 33 of the next line say whether it did.
    macro stretch ln,marker,r5
        free 16
        if ln = 23
            put 12,12,7,marker
        else
            if r5
                put 40,12,5,r5
            endif
            put 60,12,7,marker
        endif
        held ln,63,0,87
        till (ln+1)*LINE+9
        ld bc,0xf500
T = T+3
        in a,(c) : rra : ld hl,0 : adc hl,hl
T = T+12
        till (ln+1)*LINE+30
        in a,(c) : rra : adc hl,hl : ld (mask),hl
T = T+14
        again ln+1,50,63
        put ln+11,12,7,30
        next_half 122
    endm

; The same write on the last line before 16 lines of R5. C4 is 39 there. It
; reaches R7=40 after 8 lines only if C9 restarted from 0.
    macro adjust write
        free 16
        put 40,12,5,16
        put 60,12,7,40
        if write
            held 71,63,0,87
            again 72,50,63
        endif
        window 80
        put 90,12,7,30
        next_half 122
    endm

; entry: 0 odd or 1 even field, R9, C9 at the write, 1 for an odd C4, character
; stretch: line, row that R7 marks, R5
; The names appear on the page. * marks a control.
script0:
    db 0
t1_0: entry 0,7,6,0,62
t1_1: entry 1,7,6,0,62
t1_2: entry 0,7,7,0,62
t1_3: entry 1,7,7,0,62
t1_4: entry 0,7,6,0,61
t1_5: entry 1,6,6,0,62
t1_6: entry 0,6,6,0,62
t1_7: entry 1,6,6,1,62
t1_8: entry 0,6,6,1,62
t1_9: entry 0,6,5,0,62
t1_10: entry 1,6,4,1,62
t1_11: entry 0,6,7,1,62
t1_12: stretch 23,33,0
t1_13: stretch 71,0,0
t1_14: stretch 75,0,4
t1_15: adjust 1
t1_16: adjust 0
script1:
    row t1_0,"*O R9=7 C9=6 AT 62"
    row t1_1,"*E R9=7 C9=6 AT 62"
    row t1_2,"O R9=7 C9=7 AT 62"
    row t1_3,"E R9=7 C9=7 AT 62"
    row t1_4,"O R9=7 C9=6 AT 61"
    row t1_5,"E R9=6 C9=6 C4 EVEN"
    row t1_6,"O R9=6 C9=6 C4 EVEN"
    row t1_7,"E R9=6 C9=6 C4 ODD"
    row t1_8,"O R9=6 C9=6 C4 ODD"
    row t1_9,"O R9=6 C9=5 C4 EVEN"
    row t1_10,"E R9=6 C9=4 C4 ODD"
    row t1_11,"O R9=6 C9=7 C4 ODD"
    row t1_12,"*R0=87 ROW END"
    row t1_13,"R0=87 FRAME END R5=0"
    row t1_14,"R0=87 FRAME END R5=4"
    row t1_15,"R0=87 BEFORE R5 LINES"
    row t1_16,"*R5=16 NO R0 WRITE"
    db 0
    include "crtc_row_probe_data.inc"
