; One disk for the open CRTC 0 and CRTC 1 counter questions. The program finds
; the CRTC type, runs that type's trials, then prints every value as text.
; Technical information sourced from the Amstrad CPC CRTC Compendium
; by Longshot (CC BY-NC-ND), French v1.11. Each group cites its section.
;
; Every trial locks to the VSYNC edge to one microsecond, then runs a fixed
; instruction sequence. No polling loop decides when a write happens.
    org 0x1000
    jp start
; The simulation replay changes these four bytes. The disk keeps them as is.
repeats:     db 4
first_trial: db 0
last_trial:  db 255
first_page:  db 0
    include "session_common.inc"

STATUS  equ 0x8000                  ; A5 when all results are on screen
TRIALS  equ 0x8001
RESULTS equ 0x8100                  ; 8 bytes: mask, line, changed repeats, match

; T is the time in microseconds since the VSYNC start of row 30. Line 0 is
; C4=30/C9=0, so line 71 is the last line of the frame (C4=38/C9=7).
    macro till time
        if (time)-T >= 8 && (time)-T < 56
            dup ((time)-T)/8
                call eight_us
            edup
            dup ((time)-T)%8
                nop
            edup
        elseif (time)-T
            delay (time)-T
        endif
T = time
    endm
; Write a register so that the third microsecond of the OUT, which carries the
; data, is on this line and C0 (ACCC 13.2.4 p.108).
    macro put line,c0,index,value
        till (line)*64+(c0)-9
        crtc index,value
T = T+14
    endm
; Write the register that is already selected.
    macro again line,c0,value
        till (line)*64+(c0)-2
        ld bc,0xbd00+value : out (c),c
T = T+7
    endm
; Sixteen samples 32 us apart, before and after the half-line of eight lines.
; The second form samples CRTC 1 status bit 5.
    macro window line
        window_at (line)*64
    endm
    macro window_at time
        till (time)+8
        call vsync_mask
T = T+5+8+16*32-1+8
    endm
    macro window5 line
        till (line)*64+8
        call status_mask
T = T+5+8+16*32-1+8
    endm
; Count lines until VSYNC. The result uses the same line numbers as `put`.
    macro next_vsync line
        till (line)*64
        ld hl,line : jp count_lines
    endm
    macro begin
        call sync
T = 0
    endm
; Continue from line 8 of a frame whose parity is known (0 odd, 1 even).
    macro begin_parity even
        ld a,even : call sync_parity
T = 8*64
    endm

start:
    di : ld sp,0xbff0
    ld bc,0x7fc0 : out (c),c        ; base 64K on a 6128
    xor a : ld (STATUS),a
    call init
    call identify
measure_all:
    ld hl,busy_text : ld de,0xc000+80*10+20 : call print
    ld hl,RESULTS : ld de,RESULTS+1 : ld bc,0x7ff : ld (hl),0 : ldir
    ld a,(repeats) : ld (repeat_left),a
.pass:
    ld ix,RESULTS
    xor a : ld (trial),a
    ld hl,(script)
.item:
    ld a,(hl) : inc hl
    or a : jr z,.pass_done
    cp ITEM_TRIAL : jr z,.trial
    cp ITEM_TEXT : jr nz,.item
    call skip_text : jr .item
.trial:
    ld e,(hl) : inc hl : ld d,(hl) : inc hl
    inc hl : call skip_text
    push hl
    ld a,(trial) : ld b,a
    ld a,(first_trial) : cp b : jr z,.in_range : jr nc,.next
.in_range:
    ld a,(last_trial) : cp b : jr c,.next
    push de
    ld de,0xc000+80*12+20 : ld a,(repeat_left) : call hex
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
    ld de,8 : add ix,de
    ld hl,trial : inc (hl)
    pop hl
    jp .item
.pass_done:
    ld a,(trial) : ld (TRIALS),a
    ld hl,repeat_left : dec (hl) : jp nz,.pass

    ld a,(first_page) : ld (page),a
.show:
    call draw_page
    ld a,0xa5 : ld (STATUS),a
.keys:
    ld c,0x46 : call key_row : bit 2,a : jr z,.again      ; R
    ld c,0x45 : call key_row : rla : jr c,.keys           ; space
.release:
    ld c,0x45 : call key_row : rla : jr nc,.release
    ld hl,page : ld a,(pages) : inc (hl) : cp (hl) : jr nz,.show
    ld (hl),0 : jr .show
.again:
    xor a : ld (STATUS),a
    call clear
    jp measure_all

; Keep the first repeat. Count the later ones that differ from it.
store:
    ld hl,(mask) : ld de,(line)
    ld a,(repeats) : ld b,a : ld a,(repeat_left) : cp b : jr nz,.compare
    ld (ix+0),l : ld (ix+1),h : ld (ix+2),e : ld (ix+3),d
    ret
.compare:
    ld a,(ix+0) : cp l : jr nz,.changed
    ld a,(ix+1) : cp h : jr nz,.changed
    ld a,(ix+2) : cp e : jr nz,.changed
    ld a,(ix+3) : cp d : ret z
.changed:
    inc (ix+4) : ret

; Read R12 back, then the status port (ACCC 21.3 pp.246-247, 28.1.9 p.293).
identify:
    ld bc,0xbc0c : out (c),c
    ld b,0xbf : in a,(c) : ld (read_r12),a : ld e,a
    ld b,0xbe : in a,(c) : ld (read_status),a : ld d,a
    ld hl,script_other
    ld a,e : cp 0x30 : jr nz,.not0
    cp d : ld c,'3' : jr z,.found      ; types 3 and 4 mirror the read port
    ld hl,script0 : ld c,'0' : jr .found
.not0:
    ld c,'?' : or a : jr nz,.found
    ld a,d : and 0x9f : ld c,'2' : jr nz,.found
    ld hl,script1 : ld c,'1'
.found:
    ld a,c : ld (crtc_type),a : ld (script),hl
    ret

vsync_mask:
    ld bc,0xf500 : ld hl,0 : ld d,16
.loop:
    in a,(c) : rra : adc hl,hl
    ds 19,0
    dec d : jr nz,.loop
    ld (mask),hl
    ret
status_mask:
    ld bc,0xbe00 : ld hl,0 : ld d,16
.loop:
    in a,(c) : add a,a : add a,a : add a,a : adc hl,hl
    ds 17,0
    dec d : jr nz,.loop
    ld (mask),hl
    ret

; One sample per line. 0300 means no VSYNC was seen.
count_lines:
    ld bc,0xf500
.loop:
    in a,(c) : rra : jr c,.found
    inc hl : ld a,h : cp 3 : jr z,.found
    ds 47,0
    jr .loop
.found:
    ld (line),hl
    ret

; Find the frame parity from R8=1: VSYNC then starts at C0=32 in an even frame
; and at C0=0 in an odd one (ACCC 19.7.2 p.219). Lines 0-7 of the chosen frame have passed on
; return, with R8=0. On CRTC 0, R6=127 keeps the parity (ACCC 19.5.2 p.206).
; On CRTC 1 it changes every frame.
sync_parity:
    ld (wanted),a
    call sync
T = 0
    put 80,20,8,1
    till 312*64+14
    ld bc,0xf500 : in a,(c) : cpl : and 1 : ld (even_frame),a
T = T+14
    put 313,40,8,0
T = T-312*64
    ld a,(even_frame) : ld hl,wanted : cp (hl) : jr z,.right
    ld a,(crtc_type) : cp '1' : jr z,.type1
    crtc 6,25                       ; let C4 reach R6 once
    delay 312*64-14
    crtc 6,127
    delay 312*64-24                 ; two frames after `.right`, with the jumps
    jp .right
.type1:
    delay 312*64-8                  ; one frame after `.right`
.right:
T = T+12
    till 8*64-3
    ret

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
eight_us:                           ; CALL and RET
    ret

clear:
    ld hl,0xc000 : ld de,0xc001 : ld bc,0x3fff
    ld (hl),0 : ldir
    ret

; Walk the script again and print the items of the current page.
draw_page:
    call clear
    xor a : ld (trial),a : ld (walk_page),a : ld (failed),a
    ld ix,RESULTS
    ld iy,(script)
    ld hl,predictions0 : ld a,(crtc_type) : cp '0' : jr z,.table
    ld hl,predictions1
.table:
    ld (expected),hl
    call top_left
.item:
    ld a,(iy+0) : inc iy
    or a : jp z,.finish
    cp ITEM_TEXT : jr z,.text
    cp ITEM_TRIAL : jr z,.trial
    cp ITEM_COLUMN : jr z,.column
    ld hl,walk_page : inc (hl)
    call top_left
    jr .item
.column:
    ld hl,0xc000+80*2+40 : ld (cursor),hl
    jr .item
.text:
    call label
    call next_row
    jr .item
.trial:
    ld a,(iy+2) : ld (flags),a
    ld de,3 : add iy,de
    call label
    call judge
    call on_page : jr nz,.skip
    ld hl,(cursor) : ld de,22 : add hl,de : ex de,hl
    ld a,(flags) : and NO_MASK : jr nz,.line
    push de
    ld a,(ix+1) : call hex : ld a,(ix+0) : call hex
    pop de
.line:
    ld hl,5 : add hl,de : ex de,hl
    ld a,(ix+3) : call hex : ld a,(ix+2) : call hex
    inc de : ld a,(ix+4) : call digit
    inc de : ld a,(verdict) : call glyph
.skip:
    call next_row
    ld de,8 : add ix,de
    ld hl,trial : inc (hl)
    jp .item
.finish:
    ld a,(walk_page) : inc a : ld (pages),a
    ld hl,title_text : ld de,0xc000 : call print
    ld a,(crtc_type) : call glyph
    ld hl,r12_text : call print : ld a,(read_r12) : call hex
    ld hl,status_text : call print : ld a,(read_status) : call hex
    ld hl,page_text : call print : ld a,(page) : inc a : call digit
    ld hl,of_text : call print : ld a,(pages) : call digit
    ld a,(crtc_type) : and 0xfe : cp '0' : ret nz
    ld hl,legend_text : ld de,0xc000+80 : call print
    ld hl,good_text : ld a,(failed) : or a : jr z,.controls
    ld hl,bad_text
.controls:
    ld de,0xc000+80*24 : call print
    ld hl,keys_text : jp print

top_left:
    ld hl,0xc000+80*2 : ld (cursor),hl
    ret
on_page:
    ld a,(page) : ld hl,walk_page : cp (hl)
    ret
next_row:
    ld hl,(cursor) : ld de,80 : add hl,de : ld (cursor),hl
    ret
; Print the text at IY if it is on this page, and always step past it.
label:
    push iy : pop hl
    push hl : call on_page : pop hl : jr nz,.skip
    ld de,(cursor) : call print
    jr .done
.skip:
    call skip_text
.done:
    push hl : pop iy
    ret

; Compare with both RTL versions: = both, A or B one, ? neither.
judge:
    ld hl,(expected)
    call same : ld b,a
    call same : ld c,a
    ld (expected),hl
    ld a,b : add a,a : or c
    ld hl,verdicts : ld e,a : ld d,0 : add hl,de
    ld a,(hl) : ld (verdict),a : ld (ix+5),a
    ld b,a
    ld a,(flags) : and CONTROL : ret z
    ld a,b : cp '=' : jr nz,.failed
    ld a,(ix+4) : or a : ret z
.failed:
    ld a,1 : ld (failed),a
    ret
; A=1 when the four result bytes equal those at HL. HL moves past them.
same:
    push ix : pop de
    push bc
    ld bc,0x0401
.byte:
    ld a,(de) : cp (hl) : jr z,.equal
    ld c,0
.equal:
    inc hl : inc de : djnz .byte
    ld a,c
    pop bc
    ret

verdicts:   db "?BA="
title_text: db "CRTC PROBE BATCH V2 2026-12-22   CRTC TYPE ",0
r12_text:   db "   R12=",0
status_text: db " ST=",0
page_text:  db "   PAGE ",0
of_text:    db " OF ",0
legend_text: db "VSYNC BITS, LINE OF NEXT VSYNC, CHANGED REPEATS, MATCH = BOTH A B ? NONE",0
good_text:  db "CONTROLS (*) OK. TAKE THE PHOTO.",0
bad_text:   db "CONTROLS (*) DIFFER. PRESS R ONCE, THEN PHOTO.",0
keys_text:  db "  SPACE: NEXT PAGE  R: AGAIN",0
busy_text:  db "MEASURING. PLEASE WAIT. THE PICTURE JUMPS.",0

ITEM_TEXT   equ 1
ITEM_TRIAL  equ 2
ITEM_COLUMN equ 3
ITEM_PAGE   equ 4
CONTROL     equ 1
NO_MASK     equ 2
    macro row routine,options,name
        db ITEM_TRIAL : dw routine : db options,name,0
    endm
    macro heading words
        db ITEM_TEXT,words,0
    endm

; ---------------------------------------------------------------- CRTC 0

; Q1. The frame's last line with R5=20 (ACCC 11.2.2 p.83). R7=39 shows C4
; reaching 39. The next frame starts at line 92 from C9=0 and 84 from C9=8.
    macro q1 break_r4,restore_r4,new_r9
        begin
        put 64,10,5,20
        put 66,10,7,39
        if break_r4
            put 71,35,4,50
        endif
        if restore_r4
            again 71,45,38
        endif
        if new_r9
            put 71,63,9,new_r9
        endif
        window 72
        put 82,10,7,30
        put 82,30,9,7
        put 82,50,4,38
        next_vsync 84
    endm
q1_none:    q1 0,0,0
q1_break:   q1 1,0,0
q1_restore: q1 1,1,0
q1_same:    q1 1,1,7
q1_change:  q1 1,1,12

; Q2. Line 39 ends row 34 (ACCC 10.3.1.2 p.77). R9=10 on its last character
; can move C4, C9 or both. R7=35 shows the row, the line count shows C9.
    macro q2 r5,c0
        begin
        put 30,10,5,r5
        put 32,10,7,35
        if c0
            put 39,c0,9,10
        endif
        window 40
        put 48,44,9,7
        put 49,10,7,30
        next_vsync 60
    endm
q2_none:    q2 4,0
q2_r5_0_62: q2 0,62
q2_r5_0_63: q2 0,63
q2_r5_0_64: q2 0,64
q2_r5_4_62: q2 4,62
q2_r5_4_63: q2 4,63
q2_r5_4_64: q2 4,64

; Q3. R5=C9+1 on additional line C9=3 (ACCC 11.3 p.87, 11.3.1). The frame
; ends at line 76, or after C9 has wrapped, at line 108.
    macro q3 line,c0
        begin
        put 64,10,5,20
        if line
            put line,c0,5,4
        endif
        next_vsync 86
    endm
q3_none:    q3 0,0
q3_1:       q3 75,1
q3_2:       q3 75,2
q3_3:       q3 75,3
q3_30:      q3 75,30
q3_62:      q3 75,62
q3_late:    q3 76,30

; Q4. The last line with C9+1=R5=8. The write selects C9/R5, or comes too late
; (ACCC 11.2.2 p.83). The frame ends at line 72, 80 or 104.
    macro q4 r5,c0,index,value
        begin
        put 64,10,5,r5
        put 66,10,7,39
        if c0
            put 71,c0,index,value
        endif
        window 72
        put 82,10,7,30
        put 82,30,9,7
        put 82,50,4,38
        next_vsync 90
    endm
q4_none:    q4 8,0,0,0
q4_end:     q4 0,0,0,0
q4_r4_30:   q4 8,30,4,50
q4_r4_61:   q4 8,61,4,50
q4_r4_62:   q4 8,62,4,50
q4_r4_63:   q4 8,63,4,50
q4_r4_64:   q4 8,64,4,50
q4_r9_62:   q4 8,62,9,12
q4_r9_63:   q4 8,63,9,12
q4_r9_64:   q4 8,64,9,12

; Q5. Adjustment line C9=21=R9 with R5=22 (ACCC 11.2.2 pp.82-83, 13.2.4
; p.108). R4 returns to C4=39. R7=40 shows a row step at line 94.
    macro q5 r5,line,c0
        begin
        put 69,10,5,r5
        put 72,20,9,21
        put 72,40,7,40
        if line
            put line,c0,4,39
        endif
        put 94,20,9,7
        window 95
        put 104,10,7,30
        put 104,50,4,38
        next_vsync 106
    endm
q5_none:    q5 22,0,0
q5_step:    q5 30,92,28
q5_before:  q5 22,92,28
q5_0:       q5 22,93,0
q5_1:       q5 22,93,1
q5_2:       q5 22,93,2
q5_3:       q5 22,93,3
q5_m1:      q5 22,93,-1
q5_28:      q5 22,93,28

; Q6. R8=3 in the opening characters of a line with C4=R4 (ACCC 12.2
; pp.94-95, 19.8.1 pp.220-221). R9=6. An odd frame adds 1 to the R9 test.
    macro q6 even,raw7,c0
        crtc 6,127
        begin_parity even
        put 66,10,9,6
        put 66,30,7,39
        if raw7
            put 68,12,8,3           ; C9=5 and 6 count in IVM, C9=7 does not
            put 70,12,8,0
        endif
        if c0<100
            put 70+raw7,c0,8,3
            put 71+raw7,40,8,0
        endif
        window 72+raw7
        put 82,10,7,30
        put 82,30,9,7
        put 82,50,4,40              ; end a frame whose C4 has passed 38
        next_vsync 84
    endm
q6_a_none:  q6 0,0,100
q6_a_m1:    q6 0,0,-1
q6_a_0:     q6 0,0,0
q6_a_1:     q6 0,0,1
q6_a_12:    q6 0,0,12
q6_ae_0:    q6 1,0,0
q6_ae_1:    q6 1,0,1
q6_b_none:  q6 0,1,100
q6_b_m1:    q6 0,1,-1
q6_b_0:     q6 0,1,0
q6_b_1:     q6 0,1,1
q6_b_12:    q6 0,1,12
q6_be_1:    q6 1,1,1

; Q7. Odd R9 and odd R7 in IVM delay VSYNC by a line on an odd frame (ACCC
; 19.5.2 p.207). R8=0 arrives before, on and after C4=33/C9=0. Interlace is on
; from the frame before, so an odd frame starts one line later.
    macro q7 even,row_line,c0
        crtc 6,127
        begin_parity even
        put 60,20,8,1
        put 100,10,7,33
        put 321-even,12,8,3
        if c0
            put 330-even+row_line,c0,8,0
        endif
        window 331-even
        put 346,10,7,30
        put 346,30,8,0
        next_vsync 350
    endm
q7_none:    q7 0,0,0
q7_before:  q7 0,-1,12
q7_12:      q7 0,0,12
q7_after:   q7 0,1,3
q7_e_none:  q7 1,0,0
q7_e_12:    q7 1,0,12

; Q8. Two 2 us lines around the start of row 30=R7 (ACCC 13.2.2 p.107,
; 16.4.1.2 pp.170-171). They move the picture by 4 us for one frame.
    macro q8 even,mode,short
        crtc 6,127
        begin_parity even
        put 80,10,8,mode
        if short
            till short*64-12
            ld bc,0xbc00 : out (c),c
            ld bc,0xbd00 : ld de,0x013f
            out (c),d : out (c),e   ; R0=1 at C0=0, R0=63 four us later
T = T+21
            window_at short*64+4    ; the first long line starts here
        else
            window 312
        endif
        put 324,10,8,0
        next_vsync 330
    endm
q8_p_none:  q8 1,0,0
q8_p_prev:  q8 1,0,310
q8_o_none:  q8 0,1,0
q8_o_prev:  q8 0,1,310
q8_e_none:  q8 1,1,0
q8_e_prev:  q8 1,1,310
q8_e_both:  q8 1,1,311

; Q12. An odd R9=5 at C0=1 and R8=3 at C0=15 on a line with C4=R4. On an
; ordinary row this pair holds the row in one field (C0-IVM-ODD-R9-ENTRY).
; Line 69 has C9=5=R9. On line 68, C9 reaches R9 on the first IVM line.
    macro q12 even,line,ivm
        crtc 6,127
        begin_parity even
        put 60,20,7,39
        put line,1,9,5
        if ivm
            put line,15,8,3
            put 71,40,8,0
        endif
        window 72
        put 80,40,7,30
        put 80,60,9,7
        put 81,20,4,42              ; end a frame whose C4 has passed 38
        next_vsync 84
    endm
q12_on:     q12 1,69,0
q12_e_on:   q12 1,69,1
q12_o_on:   q12 0,69,1
q12_e_pre:  q12 1,68,1
q12_o_pre:  q12 0,68,1

; Q13 and Q14. IVM from C4=38/C9=1. With R9=6 the frame ends on line 67, where
; C9=3 (ACCC 19.8.1 pp.221-223). In an even frame R9=5 keeps the same IVM target.
; R9=3 does not, and comes after C0=0 has seen the last line (12.2 pp.94-95).
    macro q13 even,r5,c0,r9,exit_line
        crtc 6,127
        begin_parity even
        put 58,10,7,39
        put 62,10,5,r5
        put 64,10,9,6
        put 64,30,8,3
        if r9
            put 67,c0,9,r9
        endif
        put exit_line,26,8,0
        window 69
        put 78,10,7,30
        put 78,30,9,7
        put 78,50,5,0
        next_vsync 84
    endm
q13_none:   q13 1,3,0,0,67
q13_same:   q13 1,3,12,5,67
q13_moved:  q13 1,3,12,4,67
q14_none:   q13 1,0,0,0,68
q14_e:      q13 1,0,1,3,68
q14_o:      q13 0,0,1,3,68

; ---------------------------------------------------------------- CRTC 1

; Q9 and Q11. Rows of 4 lines in an adjustment of 10 (ACCC 11.3.2 p.87).
; R5=0 is written on one line. C4=R4 and C9=R9 then return C4 to 0 at the end
; of row 39 (Q9) or 40 (Q11). Later R5=C5+1 ends the frame a second time only
; if adjustment is still on.
    macro clear_r5 row_offset,line,c0
        begin
        put 64,10,5,10
        if line < 73
            put line,c0,5,0
        endif
        put 72,40,9,3
        if line = 73
            put line,c0,5,0
        endif
        put 73,40,4,39+row_offset
        if line > 73
            put line,c0,5,0
        endif
        put 77+4*row_offset,12,9,7
        put 77+4*row_offset,40,4,38
        put 80+4*row_offset,12,5,9+4*row_offset
        put 122,12,5,0
        next_vsync 124
    endm
q9_on:      clear_r5 0,72,12
q9_off:     clear_r5 0,73,12
q9_0:       clear_r5 0,75,0
q9_12:      clear_r5 0,75,12
q9_40:      clear_r5 0,75,40
q9_62:      clear_r5 0,75,62
q11_on:     clear_r5 1,72,12
q11_off:    clear_r5 1,73,12
q11_4_0:    clear_r5 1,76,0
q11_4_12:   clear_r5 1,76,12
q11_4_62:   clear_r5 1,76,62
q11_5:      clear_r5 1,77,12
q11_7:      clear_r5 1,79,12

; Q10. The extra line of an even frame (ACCC 11.2.3 p.85, 19.6.2 p.217). With
; R6=40, status bit 5 is 1 only if that line has C4=40 (ACCC 21.3.3 p.247).
; The bits start two lines before the extra line.
    macro q10 r5,mode
        crtc 6,40
        begin_parity 1
        put 20,12,5,r5
        put 20,40,8,mode
        window5 70+r5
        put 82+r5,12,5,0
        put 82+r5,40,8,0
        next_vsync 96
    endm
q10_none:   q10 4,0
q10_3:      q10 3,1
q10_8:      q10 8,1
q10_4:      q10 4,1
q10_2:      q10 2,1

script0:
    heading "Q1 LAST LINE, R5=20. R4 BROKEN AT 35"
    row q1_none,CONTROL,"* NO WRITE"
    row q1_break,CONTROL,"* NOT RESTORED"
    row q1_change,CONTROL,"* BACK, R9=12 AT 63"
    row q1_restore,0,"BACK AT 45"
    row q1_same,0,"BACK, R9=7 AT 63"
    heading "Q2 ORDINARY ROW END, R9=10 WRITTEN"
    row q2_none,CONTROL,"* R5=4 NO WRITE"
    row q2_r5_0_62,CONTROL,"* R5=0 C0=62"
    row q2_r5_0_63,CONTROL,"* R5=0 C0=63"
    row q2_r5_0_64,CONTROL,"* R5=0 NEXT C0=0"
    row q2_r5_4_62,0,"R5=4 C0=62"
    row q2_r5_4_63,0,"R5=4 C0=63"
    row q2_r5_4_64,0,"R5=4 NEXT C0=0"
    heading "Q3 ADDITIONAL LINE C9=3, R5=20 TO 4"
    row q3_none,CONTROL|NO_MASK,"* NO WRITE"
    row q3_late,CONTROL|NO_MASK,"* ONE LINE LATE"
    row q3_1,NO_MASK,"C0=1"
    row q3_2,NO_MASK,"C0=2"
    row q3_3,NO_MASK,"C0=3"
    row q3_30,NO_MASK,"C0=30"
    row q3_62,NO_MASK,"C0=62"
    db ITEM_COLUMN
    heading "Q4 LAST LINE, C9+1=R5=8"
    row q4_none,CONTROL,"* NO WRITE"
    row q4_end,CONTROL,"* R5=0 NO WRITE"
    row q4_r4_30,0,"R4=50 C0=30"
    row q4_r4_61,0,"R4=50 C0=61"
    row q4_r4_62,0,"R4=50 C0=62"
    row q4_r4_63,0,"R4=50 C0=63"
    row q4_r4_64,0,"R4=50 NEXT C0=0"
    row q4_r9_62,0,"R9=12 C0=62"
    row q4_r9_63,0,"R9=12 C0=63"
    row q4_r9_64,0,"R9=12 NEXT C0=0"
    heading "Q5 C9=21=R9, R5=22. R4 BACK TO C4"
    row q5_none,CONTROL,"* R4 NOT BACK"
    row q5_step,CONTROL,"* R5=30 LINE BEFORE"
    row q5_28,CONTROL,"* C0=28"
    row q5_before,0,"LINE BEFORE C0=28"
    row q5_m1,0,"C0=63 BEFORE"
    row q5_0,0,"C0=0"
    row q5_1,0,"C0=1"
    row q5_2,0,"C0=2"
    row q5_3,0,"C0=3"
    db ITEM_PAGE
    heading "Q6 C4=R4, C9=6=R9, R8=3. ODD FRAME"
    row q6_a_none,CONTROL,"* NO WRITE"
    row q6_a_12,CONTROL,"* C0=12"
    row q6_a_m1,0,"C0=63 BEFORE"
    row q6_a_0,0,"C0=0"
    row q6_a_1,0,"C0=1"
    row q6_ae_0,0,"EVEN C0=0"
    row q6_ae_1,0,"EVEN C0=1"
    heading "   C4=R4, C9=7=R9+1, R8=3. ODD FRAME"
    row q6_b_none,CONTROL,"* NO WRITE"
    row q6_b_12,CONTROL,"* C0=12"
    row q6_b_m1,0,"C0=63 BEFORE"
    row q6_b_0,0,"C0=0"
    row q6_b_1,0,"C0=1"
    row q6_be_1,0,"EVEN C0=1"
    heading "Q12 C4=R4, R9=5 AT 1, R8=3 AT 15"
    row q12_on,CONTROL,"* C9=5 NO R8"
    row q12_e_on,0,"EVEN C9=5"
    row q12_o_on,0,"ODD C9=5"
    row q12_e_pre,0,"EVEN C9=4"
    row q12_o_pre,0,"ODD C9=4"
    db ITEM_COLUMN
    heading "Q7 IVM, R7=33. R8=0 WRITTEN"
    row q7_none,CONTROL,"* ODD NO WRITE"
    row q7_e_none,CONTROL,"* EVEN NO WRITE"
    row q7_before,0,"ODD LINE BEFORE"
    row q7_12,0,"ODD C9=0 C0=12"
    row q7_after,0,"ODD LINE AFTER"
    row q7_e_12,0,"EVEN C9=0 C0=12"
    heading "Q8 R0=1 AROUND C4=R7"
    row q8_p_none,CONTROL,"* R8=0 NO WRITE"
    row q8_p_prev,CONTROL,"* R8=0 BEFORE"
    row q8_o_none,CONTROL,"* R8=1 ODD NO WRITE"
    row q8_e_none,CONTROL,"* R8=1 EVEN NO WRITE"
    row q8_o_prev,0,"R8=1 ODD BEFORE"
    row q8_e_prev,0,"R8=1 EVEN BEFORE"
    row q8_e_both,0,"R8=1 EVEN BOTH"
    heading "Q13 Q14 IVM, C4=R4, C9=3, R9=6"
    row q13_none,CONTROL,"* R5=3 EVEN R8=0"
    row q13_moved,CONTROL,"* R5=3 EVEN R9=4 R8=0"
    row q13_same,0,"R5=3 EVEN R9=5 R8=0"
    row q14_none,CONTROL,"* R5=0 EVEN"
    row q14_e,0,"R5=0 EVEN R9=3"
    row q14_o,0,"R5=0 ODD R9=3"
    db 0

script1:
    heading "Q9 R5=0 WHERE C4=R4 AND C9=R9"
    row q9_on,CONTROL|NO_MASK,"* C5=0 C0=12"
    row q9_off,CONTROL|NO_MASK,"* C5=1 C0=12"
    row q9_0,NO_MASK,"C5=3 C0=0"
    row q9_12,NO_MASK,"C5=3 C0=12"
    row q9_40,NO_MASK,"C5=3 C0=40"
    row q9_62,NO_MASK,"C5=3 C0=62"
    db ITEM_COLUMN
    heading "Q11 R5=0 ON THE SECOND ROW (C5=4..7)"
    row q11_on,CONTROL|NO_MASK,"* C5=0 C0=12"
    row q11_off,CONTROL|NO_MASK,"* C5=1 C0=12"
    row q11_4_0,NO_MASK,"C5=4 C0=0"
    row q11_4_12,NO_MASK,"C5=4 C0=12"
    row q11_4_62,NO_MASK,"C5=4 C0=62"
    row q11_5,NO_MASK,"C5=5 C0=12"
    row q11_7,NO_MASK,"C5=7 C0=12"
    heading "Q10 EXTRA LINE, STATUS BIT 5 (C4=40)"
    row q10_none,CONTROL,"* R5=4 R8=0"
    row q10_3,CONTROL,"* R5=3 R8=1"
    row q10_8,CONTROL,"* R5=8 R8=1"
    row q10_4,0,"R5=4 R8=1"
    row q10_2,0,"R5=2 R8=1"
    db 0

script_other:
    heading "THIS MACHINE HAS NO CRTC 0 OR CRTC 1."
    heading "NOTHING TO MEASURE. TAKE ONE PHOTO."
    db 0

; Simulated values, two versions per trial: A then B, each bits then line.
    include "crtc_probe_predictions.inc"

mask:       dw 0
line:       dw 0
script:     dw 0
expected:   dw 0
cursor:     dw 0
trial:      db 0
repeat_left: db 0
wanted:     db 0
even_frame: db 0
crtc_type:  db 0
read_r12:   db 0
read_status: db 0
page:       db 0
pages:      db 0
walk_page:  db 0
flags:      db 0
verdict:    db 0
failed:     db 0
    assert $ < STATUS
