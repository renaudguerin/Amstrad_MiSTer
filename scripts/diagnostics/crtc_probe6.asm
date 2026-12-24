; Disk 6: what Disk 3 D10 left open on a CPC 664 (CRTC 0) and a 6128 (CRTC 1).
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND), French v1.11, sections 7.2, 13.2.4, 13.7.1, 15.3.3,
; 19.5.2, 19.7.2 and 19.8.1.
;
; Build with crtc_probe6.py. The binary must keep the hash in crtc_probe6.sha256: it is
; the one the machines ran. sim/classic_crtc_probe6_test.cpp replays it.
;
; RUN"P6 loads it at &1000. Interrupts are off, except for one instruction in the
; HSYNC trials. Timing macros and `sync` are those of Disk 3, so a rerun of a D10
; trial repeats its writes on the same characters.
;
; T is the microsecond at which the next instruction starts, from line 0 of row 30.
;   OUT (C),r  starting at T lands inside character T-1 (T+2 less the offset of 3)
;   OUTI       starting at T has its strobe across the end of character T
;   IN A,(C)   starting at T ends its read inside character T
    org 0x1000
    jp start
repeats:     db 16                  ; &1003. 1 to 16. The simulation changes these.
first_trial: db 0                   ; &1004
last_trial:  db 255                 ; &1005
    include "session_common.inc"

STATUS  equ 0x8000                  ; A5 when the page is complete
TRIALS  equ 0x8001
CHECK   equ 0x8002
RESULTS equ 0x8100                  ; 16 bytes a trial, below
A_PAIR  equ 0                       ; MASK and LINE of the first pass
B_PAIR  equ 4                       ; the first pair that differs from A
HISTORY equ 8                       ; one bit a pass, the last in bit 0 of the second byte. 1 = not A
OTHERS  equ 10                      ; passes that were neither A nor B
SLIPS   equ 11                      ; passes in which the lock was off by a character
HAVE_B  equ 12
LINE    equ 64
FRAME   equ 312*LINE

; ------------------------------------------------------------------- timing
    macro till time
        assert (time)>=T
        if (time)-T >= 8 && (time)-T < 56
            call pad_end-((time)-T-8)
        elseif (time)-T
            delay (time)-T
        endif
T = time
    endm
    ds 48,0
pad_end: ret
    macro put line,c0,index,value
        till (line)*LINE+(c0)-9
        crtc index,value
T = T+14
    endm
    macro again line,c0,value       ; the register that is already selected
        till (line)*LINE+(c0)-2
        ld bc,0xbd00+value : out (c),c
T = T+7
    endm
    macro held ln,phase,index,value ; OUTI, the strobe ends in character phase+1
        till (ln)*LINE+phase-13
        ld bc,0xbc00+index : out (c),c
        ld bc,0xbe00 : ld hl,.payload
        outi
        jr .done
.payload: db value
.done:
T = T+21
    endm
    macro window line               ; 16 reads 32 us apart from character 11
        till (line)*LINE+8
        call vsync_mask
T = T+5+8+16*32-1+8
    endm
    macro next_vsync line
        till (line)*LINE
        ld hl,line : jp count_lines
    endm
    macro next_half line            ; the same, two reads a line
        till (line)*LINE
        ld hl,(line)*2 : jp count_halves
    endm

; Two frames before each trial check the alignment that `sync` found, on the end of
; VSYNC, line `end`: low at character 0, and in the next frame still high one
; character earlier. The trial follows in the third frame, so T is negative here.
    macro witness end,shift
        till (shift)*FRAME+(end)*LINE-3
        ld bc,0xf500 : in a,(c) : and 1 : ld (slip),a
T = T+3+4+2+4
        till (shift+1)*FRAME+(end)*LINE-1-3
        ld bc,0xf500 : in a,(c) : cpl : and 1 : ld hl,slip : or (hl) : ld (hl),a
T = T+3+4+1+2+3+2+2-(shift+2)*FRAME
    endm
    macro free end                  ; either parity
        call sync
T = 0
        witness end,0
    endm
    macro parity even               ; CRTC 1: 0 odd, 1 even
        ld a,1-(even) : call sync_parity
T = 8*LINE                          ; the trial is three frames later, and each
        witness 16,1                ; frame changes the parity
    endm
    macro field even                ; CRTC 0 with a frozen parity (19.5.2 p.206)
        ld a,even : call frozen
T = 8*LINE
        witness 8,1
    endm

; ---------------------------------------------------------------- sequencing
start:
    di : ld sp,0xbff0
    ld bc,0x7fc0 : out (c),c        ; base 64K on a 6128
    xor a : ld (STATUS),a : ld (runs),a
    call init
    call identify
measure:
    ld hl,runs : inc (hl)
    ld hl,busy_text : ld de,0xc000+80*10+20 : call print
    ld hl,RESULTS : ld de,RESULTS+1 : ld bc,0x3ff : ld (hl),0 : ldir
    ld a,(repeats) : ld (left),a
.pass:
    ld ix,RESULTS
    xor a : ld (trial),a
    ld hl,(script)
.item:
    ld a,(hl) : inc hl : or a : jr z,.passed
    ld e,a : ld d,(hl) : inc hl     ; no routine is in page 0 of its address
    call skip_text
    push hl
    ld a,(trial) : ld b,a
    ld a,(first_trial) : cp b : jr z,.in_range : jr nc,.next
.in_range:
    ld a,(last_trial) : cp b : jr c,.next
    push de
    ld de,0xc000+80*12+20 : ld a,(left) : call hex
    inc de : ld a,(trial) : call hex
    pop de
    push ix
    ld hl,0 : ld (mask),hl : ld (line),hl
    ld hl,.back : push hl
    ex de,hl : jp (hl)
.back:
    pop ix
    call store
    call normal
    ld de,0xffff : call wait_us     ; three frames for the monitor
.next:
    ld de,16 : add ix,de
    ld hl,trial : inc (hl)
    pop hl
    jr .item
.passed:
    ld a,(trial) : ld (TRIALS),a
    ld hl,left : dec (hl) : jr nz,.pass
    call check
    call draw
    ld a,0xa5 : ld (STATUS),a
keys:
    ld c,0x46 : call key_row : bit 2,a : jr nz,keys
    xor a : ld (STATUS),a
    call clear
    jp measure

; A is the pair of the first pass, B the first other pair.
store:
    ld a,(slip) : or a : jr z,.locked
    inc (ix+SLIPS)
.locked:
    ld hl,(mask) : ld de,(line)
    ld a,(repeats) : ld b,a : ld a,(left) : cp b : jr nz,.later
    ld (ix+0),l : ld (ix+1),h : ld (ix+2),e : ld (ix+3),d
.later:
    push ix : pop iy
    call same : scf : ccf : jr z,.shift
    ld bc,B_PAIR : add iy,bc
    ld a,(ix+HAVE_B) : or a : jr nz,.compare
    inc (ix+HAVE_B)
    ld (iy+0),l : ld (iy+1),h : ld (iy+2),e : ld (iy+3),d
.compare:
    call same : scf : jr z,.shift
    inc (ix+OTHERS) : scf
.shift:
    rl (ix+HISTORY+1) : rl (ix+HISTORY)
    ret
same:                               ; Z if the pair at IY is HL and DE
    ld a,(iy+0) : cp l : ret nz
    ld a,(iy+1) : cp h : ret nz
    ld a,(iy+2) : cp e : ret nz
    ld a,(iy+3) : cp d : ret

; Rotate left, then add, over the first 12 bytes of each trial.
check:
    ld a,(TRIALS) : ld c,a : ld ix,RESULTS : ld hl,0
.trial:
    ld b,12 : push ix
.byte:
    add hl,hl : jr nc,.even : inc l
.even:
    ld e,(ix+0) : ld d,0 : add hl,de : inc ix : djnz .byte
    pop ix : ld de,16 : add ix,de
    dec c : jr nz,.trial
    ld (CHECK),hl
    ret

draw:
    call clear
    ld de,0xc000 : ld hl,title_text : call print
    ld a,(type) : call glyph
    ld hl,run_text : call print : ld a,(runs) : call hex
    ld hl,r12_text : call print : ld a,(read_r12) : call hex
    ld hl,status_text : call print : ld a,(read_status) : call hex
    ld hl,check_text : call print
    ld a,(CHECK+1) : call hex : ld a,(CHECK) : call hex
    ld hl,passes_text : call print
    ld de,0xc000+80*2 : ld hl,head_text : call print
    ld de,0xc000+80*22 : ld hl,key1_text : call print
    ld de,0xc000+80*23 : ld hl,key2_text : call print
    xor a : ld (trial),a
    ld ix,RESULTS : ld hl,0xc000+80*4 : ld (cursor),hl
    ld hl,(script)
.item:
    ld a,(hl) : or a : ret z
    inc hl : inc hl
    ld de,(cursor)
    push hl : ld a,(trial) : call hex : pop hl : inc de
    call print                      ; HL is left after the name
    push hl
    ld hl,(cursor) : ld de,30 : add hl,de : ex de,hl
    push ix : pop iy
    call put_pair
    inc de : inc de
    ld bc,B_PAIR : add iy,bc
    ld a,(ix+HAVE_B) : or a : jr nz,.b
    ld hl,none_text : call print : jr .bits
.b:
    call put_pair
.bits:
    inc de : inc de
    ld a,(ix+HISTORY) : call hex : ld a,(ix+HISTORY+1) : call hex
    inc de : inc de : inc de : inc de : inc de : ld a,(ix+OTHERS) : call hex
    inc de : inc de : inc de : inc de : inc de : ld a,(ix+SLIPS) : call hex
    ld hl,(cursor) : ld de,80 : add hl,de : ld (cursor),hl
    ld de,16 : add ix,de
    ld hl,trial : inc (hl)
    pop hl
    jr .item
put_pair:
    ld a,(iy+1) : call hex : ld a,(iy+0) : call hex : inc de
    ld a,(iy+3) : call hex : ld a,(iy+2) : jp hex

; Read R12 back, then the status port (21.3 pp.246-247, 28.1.9 p.293).
identify:
    ld bc,0xbc0c : out (c),c
    ld b,0xbf : in a,(c) : ld (read_r12),a : ld e,a
    ld b,0xbe : in a,(c) : ld (read_status),a : ld d,a
    ld hl,script_other
    ld a,e : cp 0x30 : jr nz,.not0
    cp d : ld c,'3' : jr z,.found   ; types 3 and 4 mirror the read port
    ld hl,script0 : ld c,'0' : jr .found
.not0:
    ld c,'?' : or a : jr nz,.found
    ld a,d : and 0x9f : ld c,'2' : jr nz,.found
    ld hl,script1 : ld c,'1'
.found:
    ld a,c : ld (type),a : ld (script),hl
    ret

vsync_mask:
    ld bc,0xf500 : ld hl,0 : ld d,16
.loop:
    in a,(c) : rra : adc hl,hl
    ds 19,0
    dec d : jr nz,.loop
    ld (mask),hl
    ret
count_lines:                        ; one read a line. 0300 is no VSYNC
    ld bc,0xf500
.loop:
    in a,(c) : rra : jr c,counted
    inc hl : ld a,h : cp 3 : jr z,counted
    ds 47,0
    jr .loop
count_halves:                       ; characters 12 and 44 of each line
    ld bc,0xf500
.loop:
    in a,(c) : rra : jr c,counted
    inc hl : ld a,h : cp 3 : jr z,counted
    ds 15,0
    jr .loop
counted:
    ld (line),hl
    ret

; From Disk 3. With R8=1 a VSYNC starts at C0=32 in an even frame and at C0=0 in
; an odd one (19.7.2 p.219). It returns on line 8 of the chosen frame, R8=0.
sync_parity:
    ld (wanted),a
    call sync
T = 0
    put 80,20,8,1
    till FRAME+14
    ld bc,0xf500 : in a,(c) : cpl : and 1 : ld (even_frame),a
T = T+14
    put 313,40,8,0
T = T-FRAME
    ld a,(even_frame) : ld hl,wanted : cp (hl) : jr z,.right
    ld a,(type) : cp '1' : jr z,.type1
    crtc 6,25                       ; let C4 reach R6 once
    delay FRAME-14
    crtc 6,127
    delay FRAME-24                  ; two frames after `.right`, with the jumps
    jp .right
.type1:
    delay FRAME-8                   ; one frame after `.right`
.right:
T = T+12
    till 8*LINE-3
    ret
frozen:
    crtc 6,127
    jp sync_parity

key_row:
    ld b,0xf4 : ld a,14 : out (c),a
    ld b,0xf6 : ld a,0xc0 : out (c),a
    xor a : out (c),a
    ld a,c
    ld bc,0xf792 : out (c),c
    ld b,0xf6 : out (c),a
    ld b,0xf4 : in a,(c)
    ld bc,0xf782 : out (c),c
    ld bc,0xf600 : out (c),c
    ret
skip_text:
    ld a,(hl) : inc hl : or a : jr nz,skip_text
    ret
clear:
    ld hl,0xc000 : ld de,0xc001 : ld bc,0x3fff
    ld (hl),0 : ldir
    ret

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

    macro row routine,name
        db low routine,high routine,name,0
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
script_other:
    db 0

title_text:  db "DISK 6 REV 1  TYPE ",0
run_text:    db "  RUN ",0
r12_text:    db "  R12=",0
status_text: db " ST=",0
check_text:  db "  CHECK ",0
passes_text: db "  16 PASSES",0
head_text:   db "   TRIAL                      A MASK LINE  B MASK LINE  HISTORY  OTHER  SLIP",0
none_text:   db "---- ----",0
key1_text:   db "HISTORY HAS ONE BIT PER PASS. 1 IS NOT A. TYPE 1 COUNTS HALF LINES.",0
key2_text:   db "PHOTO, THEN R RUNS AGAIN. * IS A CONTROL.",0
busy_text:   db "DISK 6 MEASURING. PLEASE WAIT",0

mask:       dw 0
line:       dw 0
script:     dw 0
cursor:     dw 0
slip:       db 0
runs:       db 0
trial:      db 0
left:       db 0
wanted:     db 0
even_frame: db 0
type:       db 0
read_r12:   db 0
read_status: db 0
    assert $ < STATUS
