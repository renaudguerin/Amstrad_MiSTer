; Disk 6: what Disk 3 D10 left open on a CPC 664 (CRTC 0) and a 6128 (CRTC 1).
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND), French v1.11, sections 13.2.4, 13.7.1, 15.3.3,
; 19.7.2 and 19.8.1.
;
; Build with crtc_probe6.py. The binary must keep the hash in crtc_probe6.sha256: it is
; the one the machines ran. sim/classic_crtc_probe6_test.cpp replays it. RUN"P6 starts it.
DISK   equ 6
PASSES equ 16
    include "crtc_row_probe.inc"

; CRTC 0. The first characters of a last row when R8=3 lands on C0=1
; (19.8.1 pp.220-221). In D10 trial 000 the adjustment was armed there, but the
; frame did not end on that line: LINE 0150. A frame that does not see the
; match ends after 32 more rasters: LINE 0168 with these values.
    macro finish0
        till 82*LINE-3
        jp restore0
    endm
restore0:
T = 82*LINE
    put 82,10,7,30
    put 82,30,9,7
    put 82,50,4,40
    next_vsync 84

; D10 trial 000 and Disk 2 trial 041. R9=6 and C9=7 on line 71, after an IVM
; burst that steps over R9 on lines 68 to 70.
    macro even_limit phase
        field 1
        put 66,10,9,6
        put 66,30,7,39
        put 68,12,8,3
        put 70,12,8,0
        put 71,phase,8,3
        put 72,40,8,0
        window 73
        finish0
    endm
; The other polarity in an odd frame: R9=5 and C9=4 on line 68. `burst` makes
; line 67 an IVM line, as line 70 was above. Without it this is D10 trial 002.
    macro odd_limit burst,phase
        field 0
        put 65,40,9,5
        put 66,12,7,39
        if burst
            put 66,50,8,3
            put 67,12,8,0
        endif
        put 68,phase,8,3
        put 69,40,8,0
        window 70
        finish0
    endm
; The same in an even frame, R9=7 and C9=6 on line 70. R4 changes after the first
; characters, and C9+1=R5 ends the frame only if the adjustment was armed.
; Without the burst this is D10 trial 004.
    macro even_field burst,phase
        field 1
        put 66,10,5,8
        if burst
            put 68,50,8,3
            put 69,12,8,0
        endif
        put 70,phase,8,3
        put 70,phase+20,4,50
        put 71,40,8,0
        put 82,10,5,0
        put 82,30,4,40
        next_vsync 90
    endm

; HSYNC (15.3.3 p.151). A pulse starts at C0=46. R2 moves to `new2` inside it,
; then OUTI at `phase` writes R3=15 as character phase+1 starts. 52 falls after
; line 20 raise an interrupt. MASK is 1 if it is pending on line 71, which takes
; one fall more than one pulse a line. phase 0 leaves R3 alone.
    macro collision old3,new2,phase
        free 8
        till 20*LINE
        ld a,0xc3 : ld (0x38),a : ld hl,irq_seen : ld (0x39),hl
        ld bc,0x7f9e : out (c),c    ; ROMs off, mode 2, clear the counter
T = T+2+4+3+5+7
        if old3 != 14
            put 30,10,3,0x80+old3
        endif
        till 30*LINE+25
        ld hl,fifteen : ld bc,0xbe00
        exx
        ld bc,0xbc02 : out (c),c
        ld bc,0xbd00+new2 : ld d,3
T = T+19
        till 30*LINE+48
        out (c),c                       ; R2 at C0=47
        dec b : out (c),d               ; select R3
        exx
T = T+10
        if phase
            till 30*LINE+phase
            outi
T = T+5
        endif
        put 31,12,3,0x8e
        put 31,30,2,46
        till 71*LINE+16
        ei : nop : di
        ld hl,71 : jp count_lines
    endm
irq_seen:
    ld hl,1 : ld (mask),hl : ret

; The 52nd pulse starts on C0=46 of line 71 with R3=15, and R2 stays at 46. OUTI
; writes R3=14 as C3 reaches 15. MASK is 1 if the pulse still ends there, at C0=61.
; Otherwise C3 has to wrap and it ends 15 characters later.
    macro away phase
        free 8
        till 20*LINE
        ld a,0xc3 : ld (0x38),a : ld hl,irq_seen : ld (0x39),hl
        ld bc,0x7f9e : out (c),c
T = T+2+4+3+5+7
        put 71,10,3,0x8f
        till 71*LINE+60-6
        ld bc,0xbe00 : ld hl,fourteen
T = T+6
        if phase
            till 71*LINE+phase
            outi
T = T+5
        endif
        till 71*LINE+66
        ei : nop : di
        ld bc,0xbd8e : out (c),c
        crtc 2,46
        ld hl,72 : jp count_lines
    endm
fifteen:  db 0x8f
fourteen: db 0x8e

; CRTC 1. OUTI holds its strobe across a character edge. These trials put that
; edge on the end of a line, where D10 gave two answers on one CPC 6128.

; R0=87 on the last raster of row 32 (13.7.1.2 p.126). R7=33 marks the next row.
;   the row steps at C0=63   VSYNC is high at the first read
;   the row steps at C0=87   the frame is 40 us short if both do, and
;                            24 us long if only one of them does
    macro last_raster even,phase
        parity even
        put 12,12,7,33
        held 23,phase,0,87
        till 24*LINE+9
        ld bc,0xf500
T = T+3
        in a,(c)                    ; character 12 of line 24
        rra : ld hl,0 : adc hl,hl
T = T+12
        till 24*LINE+30
        in a,(c) : rra : adc hl,hl : ld (mask),hl
T = T+14
        again 24,50,63
        put 34,12,7,30
        next_half 122
    endm
; D10 trial 035 as it was: the write is one raster earlier.
    macro d10_split
        free 16
        put 12,12,7,33
        held 22,63,0,87
        till 23*LINE+26-3
        sample mask
T = T+13
        again 23,48,63
        put 34,12,7,30
        next_half 122
    endm

; R8=3 on raster 6 of row 32. D10 trial 000 writes on character 62 and trials 001
; to 003 on 63. The write turns the row end from raster 7 into raster 6.
    macro ivm_entry how,phase
        if how = 2
            free 16
        else
            parity how
        endif
        put 12,12,7,33
        held 22,phase,8,3
        put 23,20,8,0
        window 24
        put 34,12,7,30
        next_half 122
    endm

; The names appear on the page. * marks a control, D2 and D10 a trial of Disk 2 or 3.
t0_0: even_limit 1
t0_1: even_limit 2
t0_2: odd_limit 0,1
t0_3: odd_limit 1,1
t0_4: odd_limit 1,2
t0_5: even_field 0,1
t0_6: even_field 1,1
t0_7: collision 14,60,58
t0_8: collision 14,60,59
t0_9: collision 13,59,58
t0_10: collision 14,59,58
t0_11: collision 14,59,0
t0_12: away 60
t0_13: away 0
script0:
    row t0_0,"*D10 000  E R9=6 AT 1"
    row t0_1,"*D2 041   E R9=6 AT 2"
    row t0_2,"*D10 002  O R9=5 AT 1"
    row t0_3,"O R9=5 AFTER IVM AT 1"
    row t0_4,"*O R9=5 AFTER IVM AT 2"
    row t0_5,"*D10 004  E R9=7 AT 1"
    row t0_6,"E R9=7 AFTER IVM AT 1"
    row t0_7,"*D10 021 R2=60 14-15 AT 58"
    row t0_8,"*D10 022 R2=60 14-15 AT 59"
    row t0_9,"R2=59 13-15 AT 58"
    row t0_10,"R2=59 14-15 AT 58"
    row t0_11,"*R2=59 R3=14"
    row t0_12,"R2=46 15-14 AT 60"
    row t0_13,"*R2=46 R3=15"
    db 0
t1_0: ivm_entry 2,62
t1_1: ivm_entry 0,62
t1_2: ivm_entry 1,62
t1_3: ivm_entry 0,63
t1_4: ivm_entry 1,63
t1_5: d10_split
t1_6: last_raster 0,63
t1_7: last_raster 1,63
t1_8: last_raster 0,62
t1_9: last_raster 0,64
script1:
    row t1_0,"D10 000  R8=3 AT 62"
    row t1_1,"O R8=3 AT 62"
    row t1_2,"E R8=3 AT 62"
    row t1_3,"*O R8=3 AT 63"
    row t1_4,"*E R8=3 AT 63"
    row t1_5,"D10 035  R0=87 AT 22.63"
    row t1_6,"O R0=87 AT 23.63"
    row t1_7,"E R0=87 AT 23.63"
    row t1_8,"*O R0=87 AT 23.62"
    row t1_9,"*O R0=87 AT 24.0"
    db 0
    include "crtc_row_probe_data.inc"
