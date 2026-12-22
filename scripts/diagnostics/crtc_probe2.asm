; Technical information sourced from the Amstrad CPC CRTC Compendium
; by Longshot (CC BY-NC-ND), French v1.11. See README for the hypotheses.
; The builder imports the first disk's scheduler, parity lock and renderer.
    include "batch.inc"

title_text: db "CRTC DISK 2 V1   TYPE ",0
r12_text: db "   R12=",0
status_text: db " ST=",0
page_text: db "   TEXT PAGE ",0
of_text: db " OF ",0
legend_text: db "DECIMAL TRIAL     HEX MASK LINE CHANGES   O ODD  E EVEN  * CONTROL",0
keys_text: db "PHOTO THEN SPACE FOR NEXT PAGE OR PICTURES. R RUNS AGAIN.",0
busy_text: db "DISK 2 V1 MEASURING. PLEASE WAIT.",0

show_results:
    ld a,(first_page) : ld (page),a
.show:
    call draw_page
    ld a,0xa5 : ld (STATUS),a
.keys:
    ld c,0x46 : call key_row : bit 2,a : jr z,.again
    ld c,0x45 : call key_row : rla : jr c,.keys
    call release
    ld hl,page : ld a,(pages) : inc (hl) : cp (hl) : jr nz,.show
    call pictures
    xor a : ld (page),a : jr .show
.again:
    xor a : ld (STATUS),a
    call clear
    jp measure_all
release:
    ld c,0x45 : call key_row : rla : jr nc,release
    ret

; 4 us IN, 1 us RRA, 2 us RL. Read the first eight into H.
fast_samples:
    ld bc,0xf500
    dup 8
    in a,(c) : rra : rl h
    edup
    dup 8
    in a,(c) : rra : rl l
    edup
    ld (mask),hl
    ret
    macro fast time
        till (time)-8
        call fast_samples
T = T+8+16*7+5+3
    endm

; CRTC 0. Freeze ParityR6 or let it change on entry to row 37 (§19.5.2 p.206).
    macro field even
        ld a,even : call frozen
T = 8*64
    endm
frozen:
    crtc 6,127
    jp sync_parity

    macro finish0
        till 82*64-3
        jp restore0
    endm
restore0:
T = 82*64
    put 82,10,7,30
    put 82,30,9,7
    put 82,50,4,40
    next_vsync 84
; A. Q6 with R7 marking row 39, the origin, or a return to row 38.
; For the last two, read one bit before the second line can start.
    macro late r9,phase,flip,marker,ism
        field 0
        if flip
            put 48,20,6,37
        endif
        put 66,10,9,r9
        if marker = 38
            put 66,30,7,127
        else
            put 66,30,7,marker
        endif
        if phase < 100
            put 64+r9,phase,8,3-2*ism
        endif
        if marker = 38
            put 71,12,7,38
        endif
        if marker != 39
            till 71*64+18
            sample mask
T = T+3+4+2+4
        endif
        put 65+r9,40,8,0
        if marker = 39
            window 66+r9
        endif
        finish0
    endm

; B. C9=7 via Q6 or with R9=8 until after the final R8 write.
; R9=6 during line 70 would end the row. A Z80 cannot lower R9 and
; write R8 during the two opening characters of line 71.
    macro entry even,kind,phase
        field even
        if kind = 2
            put 66,10,9,8
        else
            put 66,10,9,6
        endif
        put 66,30,7,39
        if kind = 1
            put 68,12,8,3
            put 70,12,8,0
        endif
        if kind
            if phase < 100
                put 71,phase,8,3
            endif
            if kind = 2
                put 71,18,9,6
            endif
            if phase < 100
                put 72,40,8,0
            endif
            window 73
        else
            put 70,phase,8,3
            put 71,40,8,0
            window 72
        endif
        finish0
    endm

; C and D use an ordinary row so Last Line cannot hide the C9 comparison
; (§19.8.1 pp.220-225). R7 tags the following row.
    macro odd_row even,odd
        field even
        put 44,12,7,37+odd
        put 52+8*odd,1,9,5
        put 52+8*odd,15,8,3
        window 54+8*odd
        put 71,10,8,0
        finish0
    endm
    ; Use odd C4=37 so a change of R9 parity changes the raster
    ; seed. Move the write across ROW entry. The exit comparison is
    ; on raw 2 (6 to 5) or 3 (7 to 6). P puts the new limit on the
    ; previous row's last raster, which can itself move the landing.
    macro leave even,old,phase
        field even
        put 44,12,7,38
        put 48,10,9,old
        put 48,30,8,3
        if phase < 0
landing = 52
            if old = 6 && even = 0
landing = 51
            endif
            put landing-1,30,9,old-1
        else
landing = 52+(old-6)*even
            if phase = 100
                put landing,12,9,old-1
            else
                put landing,phase,9,old-1
            endif
        endif
        if phase < 100
            put landing+old-4,30,8,0
        endif
        window landing+old-3
        till 67*64-3
        jp exit_tail
    endm
exit_tail:
T = 67*64
    put 67,12,8,0
    put 68,12,9,7
    put 69,12,7,30
    next_vsync 80

; E. ISM leaves C9 untouched. Probe both directions (§19.6.1 p.217).
    macro extra was,phase
        field 0
        put 65,12,7,39
        put 68,12,8,was
        put 71,phase,8,1-was
        till 72*64-3
        jp extra_tail
    endm
extra_tail:
T = 72*64
    window 72
    put 82,10,7,30
    put 82,30,8,0
    next_vsync 84

; G. R5 ends adjustment at 76. Moving its target on the intercepted line
; tests whether that line has its own end (§11.2.2 pp.82-83).
    macro adjust change
        field 0
        put 64,10,5,4
        put 65,10,7,127
        if change
            put 66,10,8,1
        endif
        if change = 2
            put 76,12,5,12
        endif
        if change = 3
            put 76,12,7,40
        else
            put 76,30,7,39
        endif
        window 77
        put 87,10,7,30
        put 87,30,8,0
        put 87,50,5,0
        next_vsync 90
    endm
    macro clear_back phase
        begin
        put 64,10,5,20
        put 73,12,7,40
        put 79,phase,5,0
        put 79,27,4,39
        put 79,45,5,12
        window 80
        put 90,10,7,30
        put 90,30,4,38
        put 90,50,5,0
        next_vsync 96
    endm

; F. Row 32 uses four lines in an odd frame and five in an even one
; (§19.5.2 p.207). Shift the read train by 0..6 to cover every us.
    macro pin even,reg,phase,offset
        field even
        if reg = 7
            put 12,10,7,127
        else
            put 12,10,7,33
        endif
        put 16,12,8,3
        if reg = 7
            put 20+even,phase,7,33
        elseif reg = 8
            put 20+even,phase,8,0
        endif
        fast (20+even)*64+phase+14+offset
        till 25*64-3
        jp pin_tail
    endm
pin_tail:
T = 25*64
    put 25,10,8,0
    put 35,10,7,30
    next_vsync 50
    macro pin_adj r5,mode
        field 0
        put 64,12,5,r5
        put 68,12,8,1
        put 72,0,8,mode
        put 72,15,7,39
        fast 72*64+29
        put 75,10,8,0
        put 84,10,7,30
        put 84,30,5,0
        next_vsync 86
    endm

; CRTC 1. Enter IVM on row 38 so the last ordinary row is three
; (R9=5) or four (R9=6) lines long. Sample C4 via R6 (§21.3.3 p.247).
    macro status mode,r9,r5
        crtc 6,40
        begin_parity 1
        put 60,12,5,r5
        put 64,10,9,r9
        put 64,30,8,mode
        if mode = 1
            window5 70+r5
        else
            window5 60+r9+r5
        endif
        till 88*64-3
        jp status_tail
    endm
status_tail:
T = 88*64
    put 88,10,8,0
    put 88,30,9,7
    put 88,50,5,0
    next_vsync 90
; J. A second C4=R4 match during adjustment (§11.2.4 p.85, §11.3.2 p.87).
    macro rematch phase
        begin
        put 64,12,5,12
        if phase
            put 72,phase,4,39
        endif
        put 94,12,4,38
        put 94,40,5,0
        next_vsync 100
    endm
    macro zero mode,phase
        begin_parity 1
        put 60,12,5,10
        put 64,30,8,mode
        if mode = 3
            put 68,40,4,39
            if phase = 12
                put 69,phase,5,0
            else
                put 71,phase,5,0
            endif
            put 73,12,8,0
            put 74,10,4,38
            put 76,12,5,9
        else
            put 72,40,9,3
            if phase = 12
                put 73,12,5,0
            endif
            put 73,40,4,39
            if phase != 12
                put 75,phase,5,0
            endif
            put 77,12,9,7
            put 77,30,4,38
            put 77,50,8,0
            put 80,12,5,9
        endif
        put 122,12,5,0
        next_vsync 124
    endm

; K. Onset on an even frame, and a write at row exit (§16.4.2 p.171,
; §19.7.2 p.219). L. Extend one line, restore before either possible end
; of the following line (§13.7.1.2 p.126).
    macro mid phase
        begin_parity 1
        put 11,10,7,33
        put 12,10,8,1
        if phase < 100
            put 24,phase,8,0
        endif
        if phase < 100
            fast 24*64+phase+14
        else
            fast 24*64+14
        endif
        till 28*64-3
        jp mid_tail
    endm
mid_tail:
T = 28*64
    put 28,12,8,0
    put 30,12,7,30
    next_vsync 50
    macro terminal phase
        begin
        put 23,phase,7,32
        fast 23*64+phase+14
        put 34,12,7,30
        next_vsync 50
    endm
    macro widen phase
        begin
        put 12,12,7,33
        put 22,phase,0,87
        again 23,37,63
        fast 23*64+51
        put 34,12,7,30
        next_vsync 50
    endm
; The data strobe of OUTI spans the next CCLK edge (§4.4.4 pp.30-31).
; Keep the byte beside OUTI and jump over it after the write.
    macro held ln,phase,index,value
        till (ln)*64+phase-13
        ld bc,0xbc00+index : out (c),c
        ld bc,0xbe00 : ld hl,.payload
        outi
        jr .done
.payload: db value
.done:
T = T+21
    endm

; M. Bracket the rollover with writes one character early and late.
    macro matrix index,phase
        if index = 6
            crtc 6,127
        endif
        begin
        if index = 0
            put 12,12,7,33
            held 22,phase,0,87
            again 23,37,63
            fast 23*64+51
            put 34,12,7,30
        elseif index = 7
            held 23,phase,7,32
            window 24
            put 34,12,7,30
        elseif index = 4
            held 63,phase,4,37
            put 67,12,4,38
        elseif index = 9
            held 70,phase,9,6
            put 74,12,9,7
        elseif index = 5 || index = 15
            if index = 5
                put 64,12,5,4
                held 72,phase,5,1
            else
                put 64,12,5,1
                held 72,phase,5,0
                put 75,12,5,6
            endif
            put 110,12,5,0
        elseif index = 6
            held 39,phase,6,35
            window5 40
        else
            put 12,12,7,33
            held 22,phase,8,3
            put 23,20,8,0
            window 24
            put 34,12,7,30
        endif
        next_vsync 122
    endm

; N. Reset the GA line counter before line 20 HSYNC. On line 72 the
; interrupt from the 52nd HSYNC is pending unless one was lost. A one-instruction
; interrupt aperture makes both outcomes bounded. ROMs are off.
irq_seen:
    ld hl,1 : ld (mask),hl : ret
    macro cancel how
        begin
        till 20*64
        ld a,0xc3 : ld (0x38),a : ld hl,irq_seen : ld (0x39),hl
        ld bc,0x7f9e : out (c),c
T = T+2+4+3+5+7
        if how = 3
            till 30*64+45-7
            ld bc,0xbc02 : out (c),c : ld a,0xbd : out (0xbd),a
T = T+12
        elseif how = 4
            put 30,46,2,70
        else
            held 30,44+how,2,70
        endif
        put 31,18,2,46
        till 72*64+16
        ei : nop : di
        ld hl,72 : jp count_lines
    endm

; P. Interrupt an already active pulse for 32 us, or across C0 wrap.
    macro pause_vs phase
        begin
        if phase >= 0
            put 4,phase,0,0
            if phase
                again 8,14,63
            else
                again 4,32,63
            endif
        endif
        window 9
        next_vsync 26
    endm
; Q. R4 returns on the last adjustment character (§11.2.2 p.83).
    macro edge4 phase
        begin
        put 69,25,5,22
        put 72,21,9,3
        put 72,35,7,40
        put 75,phase,4,39
        window 76
        put 86,10,7,30
        put 86,30,9,7
        put 86,50,4,38
        next_vsync 96
    endm
; S. Order of R9 and R8 relative to C9, on an ordinary even row.
    macro edge9 even,r9,c9,order
        field even
        put 44,12,7,37
        if order = 2
            put 48+c9,21,8,3
            put 48+c9,35,9,r9
        else
            put 48+c9-order,21,9,r9
            put 48+c9,35,8,3
        endif
        window 49+c9
        put 71,10,8,0
        finish0
    endm
; Interruption on C5=0. A rematch at C5=7 must leave C5 idle even
; when the write removed what would have been a one-line adjustment.
    macro first_clear total,phase
        begin
        put 64,12,5,total
        put 72,phase,5,0
        till 73*64+15
        jp clear_tail
    endm
clear_tail:
T = 73*64+18
    put 73,40,4,39
    put 81,12,4,38
    put 84,10,5,13
    put 122,12,5,0
    next_vsync 124
    include "trials.inc"

; Repeat the experiment on every field. After the first phase lock all
; lines are 64 us, so polling once per line keeps the C0 phase even when
; the experiment changes the length of a frame. Return on SPACE.
    macro repeat_picture
        till 240*64-3
        jp poll_space
    endm
poll_space:
    ld c,0x45 : call key_row : rla : ret nc
    ld bc,0xf500
.edge:
    in a,(c) : rra : ds 56,0
    jr nc,.edge
T = 7+63      ; LD C, CALL, key_row, RLA, RET NC and LD BC take 71 us
    till 8*64-2
    jp (ix)

; Each raster has a four-byte bar in one of eight columns. The length
; of the right bar tags the memory row. Only RA=2 lights the first word.
draw_tags:
    call clear
    ld ix,0xc000
    ld c,0
.plane:
    ld b,16
.row:
    ld a,b : cp 14 : jr z,.next      ; caption on memory row 2
    ld a,c : cp 2 : jr nz,.bar
    ld (ix+0),255 : ld (ix+1),255
.bar:
    push ix : pop hl
    ld a,c : add a,a : add a,a : add a,c : add a,6
    ld e,a : ld d,0 : add hl,de
    ld (hl),255 : inc hl : ld (hl),255 : inc hl : ld (hl),255 : inc hl : ld (hl),255
    push ix : pop hl
    ld de,52 : add hl,de
    ld a,18 : sub b
.fill:
    ld (hl),255 : inc hl : dec a : jr nz,.fill
.next:
    ld de,80 : add ix,de : djnz .row
    ld de,2048-16*80 : add ix,de
    inc c : ld a,c : cp 8 : jr nz,.plane
    ret

pictures:
    ld a,(crtc_type) : cp '0' : ld iy,views0 : jr z,.next
    cp '1' : ret nz
    ld iy,views1
.next:
    ld l,(iy+0) : ld h,(iy+1) : ld a,h : or l : ret z
    push hl
    call draw_tags
    ld de,0xc000+160+2 : ld hl,caption : call print
    ld a,(crtc_type) : call glyph : inc de
    inc iy : inc iy : push iy : pop hl : call print
    push hl : pop iy
    pop hl
    ld de,.done : push de : jp (hl)
.done:
    call normal
    call release
    ld de,0xffff : call wait_us
    jr .next
caption: db "DISK 2 V1  SPACE NEXT  TYPE ",0
views0:
    dw late_picture : db "V1  ENTRY R9=6 AT 12",0
    dw odd_picture : db "V2  ODD R9=6 AND C0=0",0
    dw even_picture : db "V3  EVEN R9=6 AND C0=0",0
    dw adj_picture : db "V4  ADJUST R9=7 ODD",0
    dw adj_even : db "V5  ADJUST R9=7 EVEN",0
    dw 0
views1:
    dw plain_picture : db "V1  NO ARM",0
    dw arm_picture : db "V2  EVEN ARM",0
    dw flip_picture : db "V3  EVEN ARM THEN ODD",0
    dw after_picture : db "V4  ODD ARM AFTER SWITCH",0
    dw width_picture : db "V5  R1 AT 39 40 41",0
    dw count5 : db "V6  IVM R9=5 R5=2",0
    dw count6 : db "V7  IVM R9=6 R5=7",0
    dw 0

; Move the last row to 8 and VSYNC to 20 to put the transition in
; the middle of the picture. R4=28 keeps nine rows from VSYNC to origin.
    macro end_picture even,entry_case
        ld ix,.frame
        field even
.frame:
        put 12,10,7,20
        put 100,10,4,8
        if entry_case
            put 138,10,9,6
            put 142,12,8,3
            put 143,40,8,0
            put 144,30,9,7
        else
            put 124,10,5,10
            put 136,12,8,3
            put 152,30,8,0
            put 153,10,5,0
        endif
        put 155,10,4,28
        repeat_picture
    endm
late_picture: end_picture 0,1
adj_picture:  end_picture 0,0
adj_even:     end_picture 1,0

; A C0=0 entry on raster 2 of row 4, followed by eight rows of steady
; IVM. Eight four-line rows save 32 lines. Add four ordinary rows.
    macro raster_picture even
        ld ix,.frame
        field even
.frame:
        put 100,12,4,42
        put 106,0,8,3
        put 106,26,8,0
        put 120,10,9,6
        put 120,30,8,3
        put 152,12,8,0
        put 152,30,9,7
        put 211,10,7,34
        repeat_picture
    endm
odd_picture:  raster_picture 0
even_picture: raster_picture 1

; CRTC 1. Seed even on row 2. To leave IVM with odd C9 on row 5,
; enter with even R9 and leave with odd R9 (§19.5.3 p.210). Compare
; the row following the reload with and without a parity change.
    macro rfd_picture which
        ld ix,.frame
        begin
        till 8*64
.frame:
        put 88,12,8,3
        put 88,32,8,0
        if which = 1 || which = 2
            held 112,63,5,1
            again 113,12,0
        endif
        if which != 1
            put 113,40,9,6
            put 114,6,8,3
            put 114,20,9,7
            put 114,34,8,0
        endif
        if which = 3
            held 116,63,5,1
            again 117,12,0
        endif
        repeat_picture
    endm
plain_picture: rfd_picture 0
arm_picture:   rfd_picture 1
flip_picture:  rfd_picture 2
after_picture: rfd_picture 3
; R1=70 removes the address save if it reaches the comparator by C0=40.
width_picture:
    ld ix,width_frame
    begin
    till 8*64
width_frame:
    held 119,39,1,70
    again 120,12,40
    held 143,40,1,70
    again 144,12,40
    held 167,41,1,70
    again 168,12,40
    repeat_picture
; R6=25 keeps the adjustment visible. V6 and V7 read the raster of
; the additional line directly from the left bar (§19.6.2 p.217).
    macro count_picture r9,r5,origin
        ld ix,.frame
        begin
        till 8*64
.frame:
        put 12,10,7,21
        put 88,12,8,3
        put 88,32,8,0
        put 100,12,4,8
        put 120,10,5,r5
        put 136,10,9,r9
        put 136,30,8,3
        put origin,12,8,0
        put origin,30,9,7
        put origin,50,5,0
        put 155,10,4,29
        repeat_picture
    endm
count5: count_picture 5,2,142
count6: count_picture 6,7,148
    assert $ < STATUS
