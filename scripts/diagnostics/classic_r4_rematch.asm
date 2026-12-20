; PACK.DSK Z1 (E6C0) and Z1L (E6LATE, assemble with -DLATE).
; Original CRTC0 probe for post-entry R4/R9 selection in SHAKER E6.
; Timing calibration follows Longshot, Amstrad CPC CRTC Compendium,
; French v1.11 section 7.2 pp. 39-41, CC BY-NC-ND.
        org 0x1000
STATUS  equ 0x8000
RESULTS equ 0x8100
FRAME   equ 312*64
VS_ROW  equ 30

; CPC timing: LD rr,nn 3 us, CALL 5 us, OUT(C),r 4 us.
        macro wait_from_to from_time,to_time
        assert (to_time) >= (from_time)
        if (to_time)-(from_time) >= 56
        ld de,0+(to_time)-(from_time)-8
        call wait_usec
        else
        ; The shared delay routine requires at least 48 us in DE.
        defs (to_time)-(from_time),0
        endif
        endm

        macro crtc_write reg,value
        ld bc,0xBC00+reg : out (c),c
        ld bc,0xBD00+value : out (c),c
        endm

        macro vs_sample location
        ld bc,0xF500
        in a,(c)
        and 1
        ld (location),a
        endm

        macro trial entry_r4,new_r4,write_time,output_address
        call sync_vbl
        ; Previous VSYNC starts at C4=30,C9=0. Line 69 has C4=38,C9=5.
        wait_from_to 0,69*64+16
        crtc_write 5,22
        crtc_write 4,entry_r4
        ; Line 72 is the ordinary entry to C4=39,C9=0. For R4=38 it
        ; is in adjustment. Positive control R4=40 reaches it normally.
        wait_from_to 69*64+16+28,72*64+12
        crtc_write 9,3
        crtc_write 7,40
        wait_from_to 72*64+12+28,write_time
        crtc_write 4,new_r4
        ; Sample during the first three would-be C4=40 lines.
        wait_from_to write_time+14,76*64+8
        vs_sample output_address
        defs 64-13,0
        vs_sample output_address+1
        defs 64-13,0
        vs_sample output_address+2
        ld hl,crtc_normal : call crtc_table
        ld de,FRAME*3 : call wait_usec
        endm

        macro late_trial new_r4,write_time,output_address
        call sync_vbl
        ; R4=38; the already synchronized initial line 69 is C4=38,C9=5.
        wait_from_to 0,69*64+16
        crtc_write 5,22
        ; Line 72 starts ordinary adjustment at C4=39/C9=0.
        wait_from_to 69*64+30,72*64+12
        crtc_write 9,3
        crtc_write 7,0
        wait_from_to 72*64+12+28,write_time
        crtc_write 4,new_r4
        ; The normal R5 limit ends adjustment at line 94. A comparator
        ; that loses that limit reaches C9=3 again and restarts R5 at 108.
        wait_from_to write_time+14,94*64+8
        vs_sample output_address
        wait_from_to 94*64+8+13,125*64+8
        vs_sample output_address+1
        wait_from_to 125*64+8+13,130*64+8
        vs_sample output_address+2
        ld hl,crtc_normal : call crtc_table
        ld de,FRAME*3 : call wait_usec
        endm

entry:
        di
        ld sp,0xBFF0
        ld bc,0x7F8E : out (c),c ; Mode 2, both ROMs off.
        ld bc,0x7FC0 : out (c),c ; Base 64K on 6128.
        ld bc,0xF782 : out (c),c ; PPI mode 0, B input.
        xor a : ld (STATUS),a
        ld bc,0x7F00 : out (c),c
        ld a,0x54 : out (c),a    ; black ink 0
        inc c : out (c),c
        ld a,0x4B : out (c),a    ; white ink 1
        ld c,0x10 : out (c),c
        ld a,0x54 : out (c),a    ; black border
        ld hl,crtc_normal : call crtc_table
        ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
        ld (hl),0 : ldir
        ld hl,busy_text : call print_block

        ifdef LATE
control_ordinary:
        late_trial 38,82*64+16,RESULTS
control_false_match:
        late_trial 37,82*64+16,RESULTS+3
rematch_after_r9:
        late_trial 39,82*64+16,RESULTS+6
rematch_at_r5_end:
        late_trial 39,93*64+16,RESULTS+9

        else
control_ordinary:
        trial 40,40,75*64+16,RESULTS
control_adjust:
        trial 38,38,75*64+16,RESULTS+3
rematch_early:
        trial 38,39,74*64+16,RESULTS+6
rematch_late:
        trial 38,39,75*64+16,RESULTS+9

        endif
measurements_end:
        ld hl,result_text : call print_block
        ld ix,RESULTS
        ld de,0xC000+8*80+25
        ld a,4 : ld (cases_left),a
.draw_row:
        push de
        ld b,3
.draw_bit:
        ld a,(ix+0) : add a,'0' : call glyph
        inc ix
        inc de : inc de : inc de : inc de
        djnz .draw_bit
        pop de
        ld hl,80 : add hl,de : ex de,hl
        ld a,(cases_left) : dec a : ld (cases_left),a : jr nz,.draw_row
        ld a,0xA5 : ld (STATUS),a
finish:
        halt

; Phase calibration, equivalent to FR §7.2 pp40–41 and the byte sequence
; used by sim/asic_r0_terminal_test.cpp. The 19969-us loop walks the IN
; through successive 19968-us frames until the first active sample.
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

; Wait DE microseconds from first opcode through RET, excluding the caller's
; CALL. For the delays used here, 40 + 8*(DE/8-5) + (DE mod 8).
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

crtc_table:
        ld a,(hl) : cp 0xFF : ret z
        ld bc,0xBC00 : out (c),a : inc hl
        ld a,(hl) : inc hl : ld b,0xBD : out (c),a
        jr crtc_table

; Address is scanline zero of a character row in 80-byte Mode 2 video RAM.
print_block:
        ld e,(hl) : inc hl : ld d,(hl) : inc hl
        ld a,d : or e : ret z
.char:  ld a,(hl) : inc hl : or a : jr z,print_block
        push hl : call glyph : pop hl : inc de : jr .char
glyph:
        push bc : push de
        sub 32 : ld l,a : ld h,0
        add hl,hl : add hl,hl : add hl,hl
        ld bc,font : add hl,bc : ld b,8
.row:   ld a,(hl) : ld (de),a : inc hl
        ld a,d : add a,8 : ld d,a : djnz .row
        pop de : pop bc : ret

; R3=#8E: normal 8-line VSYNC from R7=30; C4=33 starts 24 lines after
; the sync origin. R8=0, no interlace or additional lines.
crtc_normal:
        db 0,63,1,40,2,46,3,0x8E,4,38,5,0,6,25,7,VS_ROW,8,0,9,7,12,0x30,13,0,0xFF

cases_left: db 0
busy_text:
    dw 0xC052 : db "E6 CRTC 0 - MEASURING - PLEASE WAIT",0
    dw 0
result_text:
        ifdef LATE
    dw 0xC052 : db "E6 CRTC 0 - R5 EXIT AFTER A LATE R4 REMATCH",0
    dw 0xC0F2 : db "PPI B0 AT NORMAL EXIT, BEFORE LATE EXIT, AND AT LATE EXIT.",0
    dw 0xC192 : db "BOTH NONMATCH CONTROLS MUST READ 100.",0
    dw 0xC232 : db "TRIAL                    A   B   C",0
    dw 0xC282 : db "NO REMATCH CONTROL",0
    dw 0xC2D2 : db "FALSE REMATCH CONTROL",0
    dw 0xC322 : db "R4 MATCH AT C9=10",0
    dw 0xC372 : db "R4 MATCH AT C9=21",0
        else
    dw 0xC052 : db "E6 CRTC 0 - R4 REMATCH DURING VERTICAL ADJUSTMENT",0
    dw 0xC0F2 : db "PPI B0 SAMPLES AFTER THE C9=3 BOUNDARY. 1 = VSYNC ACTIVE.",0
    dw 0xC192 : db "ORDINARY MUST READ 111. NO REMATCH MUST READ 000.",0
    dw 0xC232 : db "TRIAL                    0   1   2",0
    dw 0xC282 : db "ORDINARY CONTROL",0
    dw 0xC2D2 : db "NO REMATCH CONTROL",0
    dw 0xC322 : db "R4 MATCH PREVIOUS LINE",0
    dw 0xC372 : db "R4 MATCH CURRENT LINE",0
        endif
    dw 0xC462 : db "PHOTOGRAPH THE TABLE AND RECORD THE CPC MODEL AND CRTC CHIP.",0
    dw 0xC4B2 : db "RESET TO EXIT.",0
    dw 0xC552 : db "TIMING CALIBRATION FROM THE AMSTRAD CPC CRTC COMPENDIUM",0
    dw 0xC5A2 : db "BY LONGSHOT - CC BY-NC-ND.",0
    dw 0
font:
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,16,84,56,84,16,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,124,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 56,68,76,84,100,68,56,0
    db 16,48,16,16,16,16,56,0
    db 56,68,4,8,16,32,124,0
    db 120,4,4,56,4,4,120,0
    db 8,24,40,72,124,8,8,0
    db 124,64,64,120,4,4,120,0
    db 56,64,64,120,68,68,56,0
    db 124,4,8,16,32,32,32,0
    db 56,68,68,56,68,68,56,0
    db 56,68,68,60,4,4,56,0
    db 0,16,16,0,16,16,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,124,0,124,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 0,0,0,0,0,0,0,0
    db 56,68,68,124,68,68,68,0
    db 120,68,68,120,68,68,120,0
    db 60,64,64,64,64,64,60,0
    db 120,68,68,68,68,68,120,0
    db 124,64,64,120,64,64,124,0
    db 124,64,64,120,64,64,64,0
    db 60,64,64,92,68,68,60,0
    db 68,68,68,124,68,68,68,0
    db 56,16,16,16,16,16,56,0
    db 28,8,8,8,8,72,48,0
    db 68,72,80,96,80,72,68,0
    db 64,64,64,64,64,64,124,0
    db 68,108,84,84,68,68,68,0
    db 68,100,84,76,68,68,68,0
    db 56,68,68,68,68,68,56,0
    db 120,68,68,120,64,64,64,0
    db 56,68,68,68,84,72,52,0
    db 120,68,68,120,80,72,68,0
    db 60,64,64,56,4,4,120,0
    db 124,16,16,16,16,16,16,0
    db 68,68,68,68,68,68,56,0
    db 68,68,68,68,68,40,16,0
    db 68,68,68,84,84,84,40,0
    db 68,68,40,16,40,68,68,0
    db 68,68,40,16,16,16,16,0
    db 124,4,8,16,32,64,124,0
