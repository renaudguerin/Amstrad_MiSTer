; Third CRTC probe disk for a CPC 664 (CRTC 0) and a CPC 6128 (CRTC 1).
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND), French v1.11, with sections and pages below.
; Build with crtc_probe3.py. It takes batch.inc from the first disk, engine.inc
; and repeat.inc from the second, and writes the trial tables. The binary must
; keep the hash in crtc_probe3.sha256: it is the one the machines ran. So the
; captions keep the names D7 and D9 of the drafts, and three unused tables stay.
    include "batch.inc"

title_text: db "CRTC DISK 3 D10  TYPE ",0
r12_text: db "   R12=",0
status_text: db " ST=",0
page_text: db "   TEXT PAGE ",0
of_text: db " OF ",0
legend_text: db "TRIAL AND SETUP       MASK LINE D       O ODD  E EVEN  D CHANGES  * CONTROL",0
keys_text: db "PHOTO THEN SPACE FOR PICTURES. R RUNS AGAIN.",0
busy_text: db "DISK 3 D10 MEASURING. PLEASE WAIT",0

    include "engine.inc"

; Times are microseconds since the first line of row 30, as line and character.
; CRTC 0. Trial 044 of the second disk with an IVM burst on lines 68 to 70: R9
; stays at 8 until the write that enters IVM is over.
    macro burst_high
        field 1
        put 66,10,9,8
        put 66,30,7,39
        put 68,12,8,3
        put 70,12,8,0
        put 71,1,8,3
        put 71,18,9,6
        put 72,40,8,0
        window 73
        finish0
    endm
; No burst, and C9 and R9 of the opposite parity to trial 000.
    macro bare phase
        field 0
        put 66,10,9,5
        put 66,30,7,39
        put 68,phase,8,3
        put 69,40,8,0
        window 70
        finish0
    endm
; Break C4=R4 after the first characters of the last row. If the row end had
; already armed the adjustment, C9+1=8 ends the frame without that equality.
    macro armed phase
        field 1
        put 66,10,5,8
        put 70,phase,8,3
        put 70,phase+20,4,50
        put 71,40,8,0
        put 82,10,5,0
        put 82,30,4,40
        next_vsync 90
    endm
; Late R8 write, as in group A of the second disk, on a last row of either
; parity. Reaching R6=36 releases the parity of an even field.
    macro add_case even,total,limit
        field even
        if even
            put 44,12,6,36
        endif
        put 48,10,4,total
        put 55,30,7,total+1
        put (total-30)*8+2,10,9,limit
        put (total-30)*8+limit,12,8,3
        put (total-30)*8+limit+1,40,8,0
        window (total-30)*8+limit+2
        finish0
    endm
    macro lateadd was,phase
        field 0
        put 65,12,7,39
        put 68,12,8,was
        put 71,phase,8,1-was
        put 82,10,7,30
        put 82,30,8,0
        next_vsync 84
    endm
    macro reversed
        begin
        put 64,10,5,20
        put 73,12,7,40
        put 79,0,5,0
        put 79,27,5,12
        put 79,45,4,39
        window 80
        put 90,10,7,30
        put 90,30,4,38
        put 90,50,5,0
        next_vsync 96
    endm
; CRTC 1. Trial 053 of the second disk with the parity selected.
    macro locked even
        begin_parity even
        put 12,12,7,33
        held 22,63,8,3
        put 23,20,8,0
        window 24
        put 34,12,7,30
        next_vsync 122
    endm
    macro status6 kind,raster,phase
        crtc 6,127
        begin
        if kind
            held 40+raster,phase,6,35
        else
            put 40+raster,phase,6,35
        endif
        ; Delay the start so even the latest OUTI fits. One read
        ; before rollover and 15 after, evenly spaced by 32 us.
        till (40+raster)*64+24
        call status_mask
T = T+5+8+16*32-1+8
        next_vsync 122
    endm
    macro width total,duration
        begin
        put 4,0,0,total
        again 4,duration,63
        window 6
        next_vsync 26
    endm
    macro onset offset
        begin_parity 1
        put 11,10,7,33
        put 12,10,8,1
        fast 24*64+14+offset
        till 28*64-3
        jp mid_tail
    endm
    macro split pos
        begin
        put 12,12,7,33
        held 22,63,0,87
        ; T uses the register write phase. IN begins at T+2 after
        ; LD BC, and the nominal sample is T+3. Bracket the edge.
        till 23*64+pos-3
        sample mask
T = T+13
        again 23,48,63
        put 34,12,7,30
        next_vsync 122
    endm
; CRTC 0. IVM from row 33 to the end of the frame, with either R4 parity.
    macro steady total
        field 1
        put 44,12,6,36
        put 44,40,4,total
        put 46,12,5,0
        put 57,12,9,7
        put 57,35,8,3
        put 62+(total-37)*5,40,8,0
        put 75,12,4,38
        put 75,30,5,0
        put 75,50,9,7
        put 76,12,6,127
        next_vsync 90
    endm

; CRTC 1, even field with R8=1. Write R7=33 past the midpoint of raster 2 of
; row 33, or set it in advance and clear R8 from C0=8 to C0=20 on raster 0.
    macro mid_compare toggle
        begin_parity 1
        if toggle
            put 11,10,7,33
        endif
        put 12,10,8,1
        if toggle
            put 24,8,8,0
            again 24,20,1
            window 25
        else
            put 26,40,7,33
            window 27
        endif
        put 37,12,8,0
        put 38,12,7,30
        next_vsync 60
    endm
; CRTC 0. A normal pulse begins at 46 with width 14. At 47 move R2
; to its terminal character, 60. Does a held extension to 15 prevent
; the fall, or do we see two falls? Compare the adjacent OUTI cases
; and an ordinary OUT on 60. Same interrupt window as group N of the second
; disk, one line earlier to test for a gain instead of a loss.
    macro collision phase,direct
        begin
        till 20*64
        ld a,0xc3 : ld (0x38),a : ld hl,irq_seen : ld (0x39),hl
        ld bc,0x7f9e : out (c),c
T = T+2+4+3+5+7
        till 30*64+25
        ld hl,extend_byte
        if direct
            ld bc,0xbd8f
        else
            ld bc,0xbe00
        endif
        exx
        ld bc,0xbc02 : out (c),c
        ld bc,0xbd3c : ld d,3
T = T+19
        till 30*64+48
        out (c),c                       ; R2=60 at C0=47
        dec b : out (c),d               ; select R3
        exx                             ; restore HL and BC for the data write
T = T+10
        if direct
            till 30*64+phase+1
            out (c),c
T = T+4
        else
            till 30*64+phase
            outi
T = T+5
        endif
        again 31,12,0x8e
        put 31,30,2,46
        till 71*64+16
        ei : nop : di
        ld hl,71 : jp count_lines
    endm
; Point R7 at a row that C4 has just entered, then at the next one. The reads
; start three lines before that row, so a pulse on the first row shows too.
    macro rearm kind
        if kind >= 6
            field 0
        else
            begin
        endif
        if kind = 2
            ; Origin but C4 stays 0. Keep R7 equal through the seam.
            put 72,0,7,0
            put 72,30,4,0
            window 77
            put 86,10,4,38
        elseif kind >= 3 && kind <= 5
            if kind = 5
                put 62,12,5,2
            endif
            if kind = 3
                put 64,15,7,0
            else
                put 64,0,7,38
                if kind = 4
                    again 64,15,0
                else
                    again 64,15,39
                endif
            endif
            window 69
            if kind = 5
                put 79,10,5,0
            endif
        else
            if kind = 7
                put 32,12,8,3
                put 36,0,7,35
                again 36,15,36
                window 37
            else
                if kind = 6
                    put 32,12,8,1
                endif
                put 40,0,7,35
                again 40,15,36
                if kind = 1
                    again 40,30,35
                endif
                window 45
            endif
            if kind >= 6
                put 54,10,8,0
            endif
        endif
        put 87,30,7,30
        next_vsync 90
    endm

; Trial 032 with the IVM exit on the last raster before the new row.
    macro exit_ivm
        field 0
        put 32,12,8,3
        put 36,0,7,35
        again 36,15,36
        put 40,12,8,0
        window 41
        put 87,30,7,30
        next_vsync 90
    endm
; After 51 normal falls, start the 52nd pulse at 71.46. Its original
; end is at 57 for extension and 58 for zero.
; EI, NOP, DI admits the original fall before either later end.
    macro terminal_irq oldwidth,phase,width
        begin
        till 20*64
        ld a,0xc3 : ld (0x38),a : ld hl,irq_seen : ld (0x39),hl
        ld bc,0x7f9e : out (c),c
T = T+2+4+3+5+7
        put 71,10,3,0x80+oldwidth
        till 71*64+phase-6
        ld bc,0xbe00
        if width = 15
            ld hl,extend_byte
        elseif width = 11
            ld hl,eleven_byte
        else
            ld hl,zero_byte
        endif
T = T+6
        till 71*64+phase
        outi
T = T+5
        till 71*64+50+oldwidth
        ei : nop : di
        ; Both paths restore width and position before the next pulse.
        ld bc,0xbd8e : out (c),c
        crtc 2,46
        ld hl,72 : jp count_lines
    endm
    include "trials.inc"

    include "repeat.inc"

; Pictures. The caption is on memory row 2, so it shows again wherever the
; display returns to that row.
pictures:
    ld a,(crtc_type) : cp '0' : ld iy,views0 : jr z,.next
    cp '1' : ret nz
    ld iy,views10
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
caption: db "DISK 3 D7  SPACE NEXT  TYPE ",0
views0:
    dw standard : db "V1  R6 OUT",0
    dw brief : db "V2  R6 OUTI  LAST",0
    dw 0
views1:                             ; unused draft of views10
    dw standard : db "V1  R6 OUT",0
    dw brief : db "V2  R6 OUTI",0
    dw control : db "V3  RFD 4 ODD",0
    dw direct : db "V4  RFD OUT 3 AND 6 ODD",0
    dw even4 : db "V5  RFD 4 EVEN",0
    dw odd5 : db "V6  RFD 5 ODD",0
    dw base5 : db "V7  RFD 5 EVEN R12",0
    dw both : db "V8  MISS 0 AND RFD 5 AT 6  LAST",0
    dw 0

; Left staircase = RA modulo 8. Right bar length = 4+2*memory row
; bytes. The alternative base at R12=32h has a separate right stripe.
draw_tags:
    call clear
    ld ix,0xc000
    ld c,0
.plane:
    ld b,10
.row:
    ld a,b : cp 8 : jr z,.next
    call stair
    push ix : pop hl
    ld de,50 : add hl,de
    ld a,12 : sub b : add a,a
.fill:
    ld (hl),255 : inc hl : dec a : jr nz,.fill
.next:
    ld de,80 : add ix,de : djnz .row
    ld de,1024-10*80 : add ix,de
    call stair
    ld (ix+66),255 : ld (ix+67),255 : ld (ix+68),255 : ld (ix+69),255
    ld (ix+70),255 : ld (ix+71),255 : ld (ix+72),255 : ld (ix+73),255
    ld de,1024 : add ix,de
    inc c : ld a,c : cp 8 : jr nz,.plane
    ret
stair:
    push ix : pop hl
    ld a,c : add a,a : add a,a : add a,c : add a,6
    ld e,a : ld d,0 : add hl,de
    ld (hl),255 : inc hl : ld (hl),255 : inc hl : ld (hl),255 : inc hl : ld (hl),255
    ret

; Bar, gap, then a full-width white band on rows 11..14. If the
; equality takes effect, the second line of row 12 is cut in half.
band:
    ld ix,0xc000+80*10
    ld b,8
.plane:
    push bc
    push ix : pop hl
    ld d,h : ld e,l : inc de
    ld bc,80*5-1 : ld (hl),0 : ldir
    push ix : pop hl
    ld de,80 : add hl,de
    ld d,h : ld e,l : inc de
    ld bc,80*4-1 : ld (hl),255 : ldir
    pop bc
    ld de,2048 : add ix,de : djnz .plane
    ret
    macro stripe shortwr
        call band
        ld ix,.frame
        begin
        till 8*64
.frame:
        if shortwr
            held 169,20,6,12
        else
            put 169,20,6,12
        endif
        again 170,12,25
        repeat_picture
    endm
standard: stripe 0
brief: stripe 1

; R5=1 for one character at the end of raster 0 of a row (RFD, §11.6 pp.89-92).
; R8=3 then 0 sets the parity before the origin (odd) or after it (even), in
; every field so that the picture does not alternate.
one: db 1
    macro rfd target,even,change
        ld ix,.frame
        begin
        till 8*64
.frame:
        if even
            put 88,12,8,3
            again 88,32,0
        else
            put 18,28,8,3
            again 18,35,0
        endif
        ; Keep the OUTI and immediate restore adjacent, like
        ; classic_rfd_aperture.asm.
        till (72+target*8)*64+63-13
        ld bc,0xbc05 : out (c),c
        ld bc,0xbe00 : ld hl,one : outi
        ld bc,0xbd00 : out (c),c
T = T+25
        if change
            put 113,28,12,0x32
            again 122,28,0x30
        endif
        if target = 4 && even = 0
            ; That program toggles R8 one microsecond apart from this one.
            till 106*64+26-11
            ld bc,0xbc08 : out (c),c
            ld a,0 : ld bc,0xbd00 : out (c),a : out (c),c
T = T+20
        endif
        repeat_picture
    endm
control: rfd 4,0,0
; Use a direct OUT on both the early control and the penultimate raster.
direct:
    ld ix,direct_frame
    begin
    till 8*64
direct_frame:
    put 18,28,8,3
    again 18,35,0
    put 96,63,5,1
    again 97,12,0
    put 126,63,5,1
    again 127,12,0
    repeat_picture
even4: rfd 4,1,0
odd5: rfd 5,0,0
base5: rfd 5,1,1
; Same odd seed as V6. Miss the first save. On row 1 exchange the
; base for three lines. After an early odd arm on row 2, repeat
; that base change on row 3 as a control. The first arm normalises
; MA before the second arm on the penultimate raster of row 5.
    macro arm_at pos
        till pos*64+63-13
        ld bc,0xbc05 : out (c),c
        ld bc,0xbe00 : ld hl,one : outi
        ld bc,0xbd00 : out (c),c
T = T+25
    endm
both:
    ld ix,v8_frame
    begin
    till 8*64
v8_frame:
    put 18,28,8,3
    again 18,35,0
    put 79,30,1,20
    again 80,4,40
    put 82,28,12,0x32
    again 85,28,0x30
    arm_at 88
    put 98,28,12,0x32
    again 101,28,0x30
    arm_at 118
    repeat_picture
    assert $ < STATUS

; CRTC 0, trials 038 to 045 (C0-IVM-ODD-R9-EXIT, §19.8.1 p.221). Change R9 one
; character before or after IVM ends on an odd row. VSYNC marks the next row.
    macro exit_case even,old,when9
        field even
        put 32,12,7,36
        put 40,10,9,old
        put 40,32,8,3
        if when9 < 30
            put 43,when9,9,13-old
        endif
        put 43,30,8,0
        if when9 > 30
            put 43,when9,9,13-old
        endif
        window 44
        ; Restore on row 37 after either 7-line row 36. Avoid a W9 on its last raster.
        put 56,12,9,7
        put 65,12,7,30
        next_vsync 80
    endm

; Trials 038 to 045 run after both passes of the others, in two passes of
; their own. They ignore first_trial and last_trial.
exit_batch:
    ld a,(crtc_type) : cp '0' : jp nz,show_results
    ld a,(repeats) : ld (repeat_left),a
.pass:
    ld ix,RESULTS+38*8
    ld a,38 : ld (trial),a
    ld hl,exit_table
.next:
    ld e,(hl) : inc hl : ld d,(hl) : inc hl : push hl
    push ix
    ld hl,.back : push hl
    ex de,hl : jp (hl)
.back:
    pop ix
    call store
    call normal
    ld de,0xffff : call wait_us
    ld de,8 : add ix,de
    pop hl
    ld a,(trial) : inc a : ld (trial),a
    cp 46 : jr nz,.next
    ld (TRIALS),a
    ld hl,repeat_left : dec (hl) : jr nz,.pass
    jp show_results

; CRTC 0 prints its 46 rows without headings. The measurement script comes back
; for the R key.
draw_merged:
    ld a,(crtc_type) : cp '0' : jp nz,draw_page
    ld hl,merged : ld (script),hl
    call draw_page
    ld hl,script0 : ld (script),hl
    ret
legend8:
    ld de,0xc000+80
    ld a,(crtc_type) : cp '0'
    ld hl,compact : jp z,print
    ld hl,legend_text : call print
    ld de,0xc000+80*24 : ld hl,keys_text : jp print
compact: db "TRIAL AND SETUP       MASK LINE D       PHOTO THEN SPACE FOR PICTURES  R REPEAT",0
    include "exits.inc"
    assert $ < STATUS

views9:                             ; unused draft of views10
    dw standard : db "V1  R6 OUT",0
    dw brief : db "V2  R6 OUTI",0
    dw control : db "V3  RFD 4 ODD",0
    dw direct : db "V4  RFD OUT 3 AND 6 ODD",0
    dw even4 : db "V5  RFD 4 EVEN",0
    dw odd5 : db "V6  RFD 5 ODD",0
    dw base5 : db "V7  RFD 5 EVEN R12",0
    dw both : db "V8  MISS 0 AND RFD 5 AT 6  NEXT",0
    dw origin_view : db "V9",0
    dw 0

; CRTC 1, V9 (C1-RFD-PARITY, §§11.6.1-2 pp.90-91). An OUTI writes R5=1 on the
; last character of a frame, so the write crosses the origin.
; Draw six steps. The first and seventh memory rows are widely separated
; so the base and the pointer saved by the last step cannot look alike.
origin_view:
    call clear
    ld ix,0xc000+6
    ld b,8
.plane:
    push bc
    push ix : pop hl
    ld c,6
.step:
    call paint_bar
    ld de,80 : add hl,de
    dec c : jr nz,.step
    ld de,8 : add hl,de
    call paint_bar
    ld de,2048 : add ix,de
    pop bc : djnz .plane
    ld de,0xc000+80+43 : ld hl,v9_title : call print
    ld de,0xc000+160+43 : ld hl,v9_order : call print
    ld de,0xc000+240+43 : ld hl,v9_key : call print

    ; SPACE returns through origin_done.
    ld hl,origin_done : push hl
    ld ix,origin_frame
    begin
    till 8*64
origin_frame:
    ; Standard VS at row 30 on entry and row 18 thereafter. Six rows
    ; of reference, six of odd-arm control and six of even-arm test.
    put 18,28,8,3
    again 18,35,0
    put 22,12,7,18
    put 24,12,6,6
    put 74,12,4,5
    held 119,63,5,1
    again 122,12,0
    held 167,63,5,1
    again 170,12,0
    put 172,12,4,26
    repeat_picture
origin_done:
    ; The last frame still needs its 18/26 split. Cross VS and the
    ; following origin (72 lines later) before normal restores 30/38.
    call rising
    delay 80*64
    ret
paint_bar:
    ld b,8
.bar:
    ld (hl),255 : inc hl : djnz .bar
    ret
v9_title: db "DISK 3 D9   V9   TYPE 1   NEXT",0
v9_order: db "REFERENCE    ODD    EVEN",0
v9_key: db "R5 OUTI AT ORIGIN",0
    assert $ < STATUS

views10:
    dw standard : db "V1  R6 OUT",0
    dw brief : db "V2  R6 OUTI",0
    dw control : db "V3  RFD 4 ODD",0
    dw direct : db "V4  RFD OUT 3 AND 6 ODD",0
    dw even4 : db "V5  RFD 4 EVEN",0
    dw odd5 : db "V6  RFD 5 ODD",0
    dw base5 : db "V7  RFD 5 EVEN R12",0
    dw both : db "V8  MISS 0 AND RFD 5 AT 6  NEXT",0
    dw origin_view : db "V9",0
    dw source_view : db "V10",0
    dw 0

; CRTC 1, V10 (C1-MA-SOURCE, C1-RFD-PARITY, §§11.6, 17.4.2 and 19.8.2,
; pp.89-92, 184-185 and 226).
; Six short frames fill one 312-line field. Each asks which address source
; survives a row end. Memory rows 0-5 step a bar to the right and row 6
; has only its number. Bytes 0-13 of rows 1-6 and 36-47 of every row stay
; blank: R1=70 shows them on either side of HSYNC, outside the usual 40
; characters, so the wide rows keep a black border.
source_view:
    call clear
    ld ix,0xc000+12
    ld b,8
.plane:
    push bc
    push ix : pop hl
    ld c,6
.row:
    call paint_four
    ld de,80 : add hl,de            ; next row, four bytes further right
    dec c : jr nz,.row
    ; R12=32h starts at byte 400h. Mark it with two bars.
    push ix : pop hl
    ld de,0x400 : add hl,de
    call paint_four
    ld de,20 : add hl,de
    call paint_four
    ld de,2048 : add ix,de
    pop bc : djnz .plane
    ; Odd rasters alone carry a mark at the right edge. An even IVM row
    ; hides it, an odd one makes it solid. This shows the field.
    ld ix,0xc800+76
    ld b,4
.odd:
    push bc
    push ix : pop hl
    ld c,6
.mark:
    call paint_four
    ld de,76 : add hl,de
    dec c : jr nz,.mark
    ld de,4096 : add ix,de
    pop bc : djnz .odd
    ld hl,v10_text
    ld de,0xc000+48 : call print
    ld de,0xc000+80+48 : call print
    ld de,0xc000+160+48 : call print
    ld de,0xc000+240+48 : call print
    ld de,0xc000+320+48 : call print
    ld de,0xc000+400+48 : call print
    ld de,0xc000+480+48 : call print
    ld de,0xc400+48 : call print

    ld hl,source_done : push hl     ; SPACE returns through a handoff
    ld ix,source_frame
    begin
    till 8*64
    ; R8=3 then 0 on raster 0 with odd R9 makes the field even (p.90).
    macro even_field line
        put line,12,8,3
        again line,32,0
    endm
source_frame:
    put 22,12,7,12                  ; VS on row 12 of the sixth frame
    put 24,12,6,5
    ; 1. Lines 72-111. Reference: rows 0-4, the last save is row 5.
    put 74,12,4,4
    ; 2. Lines 112-135. R1 above R0 throughout, progressive.
    put 112,12,1,70
    put 114,12,4,2
    ; 3. Lines 136-155. R1 above R0, three IVM rows then a progressive one.
    put 136,28,8,3
    put 138,12,4,3
    put 148,28,8,0
    ; 4. Lines 156-187. Even arm at the end of progressive row 1.
    even_field 156
    put 157,12,1,40
    arm_at 171
    ; 5. Lines 188-215. The same arm at the end of IVM row 1, C9=6.
    even_field 188
    put 196,28,8,3
    arm_at 199
    put 200,28,8,0
    ; 6. Lines 216-255 visible. Even arm on 1/0, then R1 above R0 across
    ; the end of row 1. R12 moves for row 3 alone.
    even_field 216
    put 218,12,4,20
    arm_at 224
    put 226,12,1,70
    put 232,12,1,40
    put 239,28,12,0x32
    put 247,28,12,0x30
    till 264*64-3
    jp poll_space
source_done:
    ; Cross VS and the next origin before `normal` restores 30/38.
    call rising
    delay 80*64
    ret
paint_four:
    ld b,4
.byte:
    ld (hl),255 : inc hl : djnz .byte
    ret
v10_text:
    db "0 BASE  D10 V10 TYPE 1 LAST",0
    db "1",0
    db "2",0
    db "3",0
    db "4",0
    db "5",0
    db "6",0
    db "B MOVED BASE",0
    assert $ < STATUS
