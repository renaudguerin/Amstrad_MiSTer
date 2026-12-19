; 6128 Plus STATUS2, 19 December 2026. Default P1V3 (IMG_4544.HEIC).
; -DP1R96 for even R9 and one adjustment line (IMG_4546.HEIC).
; -DP1SWEEP for the R8=1 adjustment sweep across row heights (IMG_4547.HEIC).
; Assemble with sjasmplus --raw=P1V3.CPR plus_status2_probe.asm
; Preserve the exact program and read cadence for the T80 regression.
        org 0
        db "RIFF" : dd 16396 : db "AMS!cb00" : dd 16384

; Cold-boot Plus cartridge. Copy the loader out of the cartridge window
; before disabling ROM and transferring control to the RAM payload.
        org 0 ; fileorg-ok, bank zero begins after the 20-byte CPR header
        di
        ld sp,0xBFF0
        ld bc,0x7FC0 : out (c),c ; Base 64 KiB configuration.
        ld bc,0x7F8A : out (c),c ; Keep lower ROM active for the copy.
        ld hl,loader
        ld de,0x9000
        ld bc,image_end-loader
        ldir
        jp 0x9000
loader:
        ld hl,0x9000+probe-loader
        ld de,0x1000
        ld bc,image_end-probe
        ldir
        ld bc,0x7F8E : out (c),c ; Disable ROMs before executing low RAM.
        jp 0x1000
probe:
; CRTC type 3 STATUS2 B5/B7. Timing reference: Amstrad CPC CRTC
; Compendium by Longshot, CRTC 3 vertical adjustment and sync interlace.
        disp 0x1000

STAGE    equ 0x1ff0
BUFFER   equ 0x2000
LINE     equ 64
STRIDE   equ 17
WINDOW   equ LINE+1

        ; Table of repeating intervals, measured in CRTC characters.
        struct Case
r8:     byte
r5:     byte
count:  word
stride_inverse: word
long_delta: word
short_delta: word
adjustment_offset: word
extra_offset: word
lines:  word
window_bytes: byte  ; P1SWEEP reuses the original P1 window length for R9.
        ends

        macro geometry interlace, adjustment, total, inverse, longer, shorter, extra_byte
        assert (STRIDE*inverse)%total == 1
        db interlace,adjustment
        dw total,inverse,(longer*inverse)%total,(shorter*inverse)%total
        dw (((adjustment-1)*LINE+1)*inverse)%total,((adjustment*LINE+1)*inverse)%total
        dw total/LINE
        db extra_byte
        endm

entry:
        ; The photographed cartridge jumps over the original P1 driver.
        ; Keep its bytes, display strings and entry points for exact replay.
        jp diagnose
        di
        ld sp,0xbff0
        xor a : ld (STAGE),a
        ld bc,0x7f8e : out (c),c
        ld bc,0x7fc0 : out (c),c
        ld bc,0xf782 : out (c),c
        ld hl,test_crtc : call set_crtc
        ld ix,cases
        ld iy,results
        call run_case
        ld iy,results+WINDOW : call run_case
        ld iy,results+2*WINDOW : call run_case
        ld iy,results+3*WINDOW : call run_case
        call show_results
        ld a,0x80 : ld (0xbf01),a
        halt
.stop:  jr .stop

run_case:
        push iy
        ld bc,0xbc05 : out (c),c
        ld b,0xbd : ld a,(ix+Case.r5) : out (c),a
        ld bc,0xbc08 : out (c),c
        ld b,0xbd : ld a,(ix+Case.r8) : out (c),a
        ld de,30000 : call wait_usec
        ld c,3 : call capture
        call extract
        ld iy,repeated
        ld c,3 : call capture
        call extract
        pop hl
        ld de,repeated : ld b,(ix+Case.window_bytes)
.repeat:
        ld a,(de) : xor (hl) : and 0xa1 : jr z,.next
        ld a,1 : ld (repeat_failed),a
.next:  inc de : inc hl : djnz .repeat
        ld c,2 : call capture
        call status1_check
        ld de,Case : add ix,de
        ret

; Keep the production Z80 read loop from the edge probe. Each read is
; 17 microseconds apart with normal Plus WAIT, visiting every phase once.
capture:
        ld hl,STAGE : inc (hl)
        ld b,0xbc : out (c),c
        ld bc,0xbf00
        ld hl,BUFFER : ld e,(ix+Case.count) : ld d,(ix+Case.count+1)
sample_loop:
        in a,(c)
        ld (hl),a
        inc hl
        dec de
        ld a,d : or e
        nop : nop
        jr nz,sample_loop
        ret

; Bit 0 goes low on the final body character, once per field. In interlace
; the distance between the two anchors says which field comes next.
extract:
        ld hl,BUFFER : ld c,(ix+Case.count) : ld b,(ix+Case.count+1)
        ld e,0
.find:  bit 0,(hl) : jr nz,.skip
        inc e
        ld a,e : cp 1 : jr nz,.second
        ld (anchor_a),hl : jr .skip
.second:
        cp 2 : jp nz,control_bad
        ld (anchor_b),hl
.skip:  inc hl : dec bc : ld a,b : or c : jr nz,.find
        ; HARDWARE VERIFIED 6128 Plus, P1V2, IMG_4543.HEIC
        ; Two B0 lows in both modes.
        ; Infer which field contains the extra line from their spacing.
.sync:  ld a,e : cp 2 : jp nz,control_bad
        ld hl,(anchor_b) : ld de,(anchor_a) : or a : sbc hl,de
        ld e,(ix+Case.long_delta) : ld d,(ix+Case.long_delta+1)
        or a : sbc hl,de
        jr z,.first_long
        add hl,de
        ld e,(ix+Case.short_delta) : ld d,(ix+Case.short_delta+1)
        or a : sbc hl,de : jp nz,control_bad
        ld hl,(anchor_b) : jr .collect
.first_long:
        ld hl,(anchor_a)
.collect:
        ld e,(ix+Case.extra_offset) : ld d,(ix+Case.extra_offset+1)
        jr collect_window

collect_window:
        ; Switch to a zero-based buffer index. Both index and displacement
        ; are below count. Subtract count once if needed, including carry.
        ld bc,BUFFER : or a : sbc hl,bc
        ld c,(ix+Case.count) : ld b,(ix+Case.count+1)
        call add_mod_count
        ld de,BUFFER : add hl,de
        ld e,(ix+Case.stride_inverse) : ld d,(ix+Case.stride_inverse+1)
        ld a,WINDOW
.next:  push af
        ld a,(hl) : ld (iy+0),a : inc iy
        ld a,h : sub high BUFFER : ld h,a
        call add_mod_count
        ld a,h : add a,high BUFFER : ld h,a
        pop af : dec a : jr nz,.next
        ret

add_mod_count:
        add hl,de : jr c,.wrap
        or a : sbc hl,bc : ret nc
        add hl,bc : ret
.wrap:  or a : sbc hl,bc : ret

; STATUS1 bit 0 is high once per scanline and has a single phase modulo 64.
; Check it in a separate capture with the same sampler and geometry.
status1_check:
        ld a,0xff : ld (s1_phase),a
        ld de,0 : ld hl,BUFFER
        ld c,(ix+Case.count) : ld b,(ix+Case.count+1)
.loop:  bit 0,(hl) : jr z,.next
        inc de
        ld a,(s1_phase) : cp 0xff : jr nz,.compare
        ld a,l : and 63 : ld (s1_phase),a : jr .next
.compare:
        ld a,l : and 63 : push bc : ld b,a
        ld a,(s1_phase) : cp b : pop bc : jr nz,control_bad
.next:  inc hl : dec bc : ld a,b : or c : jr nz,.loop
        ld a,d : cp (ix+Case.lines+1) : jr nz,control_bad
        ld a,e : cp (ix+Case.lines) : ret z
control_bad:
        ld a,1 : ld (control_failed),a : ret

set_crtc:
        ld bc,0xbc00
.reg:   out (c),c : ld b,0xbd : ld a,(hl) : out (c),a
        inc hl : inc c : ld b,0xbc : ld a,c : cp 14 : jr nz,.reg
        ret

show_results:
        ld hl,normal_crtc : call set_crtc
        ld bc,0x7f8e : out (c),c
        ld bc,0x7f00 : out (c),c : ld a,0x54 : out (c),a
        inc c : out (c),c : ld a,0x4b : out (c),a
        ld c,0x10 : out (c),c : ld a,0x54 : out (c),a
        ld hl,0xc000 : ld de,0xc001 : ld bc,0x3fff : ld (hl),0 : ldir
        ld hl,labels : call print_block
        ld a,(control_failed) : ld de,0xc000+2*80+10 : call print_flag
        ld a,(repeat_failed) : ld de,0xc000+2*80+25 : call print_flag
        ld ix,results
        ld hl,result_rows
.row:   ld e,(hl) : inc hl : ld d,(hl) : inc hl
        ld a,d : or e : ret z
        push hl : call print_window : pop hl : jr .row

print_flag:
        or a : ld hl,ok_text : jr z,print_string
        ld hl,fail_text : jr print_string

print_block:
        ld e,(hl) : inc hl : ld d,(hl) : inc hl
        ld a,d : or e : ret z
        call print_string : jr print_block
print_string:
        ld a,(hl) : inc hl : or a : ret z
        push hl : call glyph : pop hl : inc de : jr print_string

print_window:
        ld c,0x20 : push ix : push de : call print_bits
        pop hl : ld de,80 : add hl,de : ex de,hl
        pop ix : ld c,0x80 : push ix : push de : call print_bits
        pop hl : ld de,80 : add hl,de : ex de,hl
        pop ix : ld c,1
print_bits:
        ld b,WINDOW
.next:  ld a,(ix+0) : inc ix : and c : ld a,'0' : jr z,.digit
        inc a
.digit: call glyph : inc de
        ld a,b : cp 2 : jr nz,.no_gap : inc de
.no_gap:
        djnz .next : ret

glyph:
        push bc : push de : sub 32 : ld l,a : ld h,0
        add hl,hl : add hl,hl : add hl,hl
        ld bc,font : add hl,bc : ld b,8
.row:   ld a,(hl) : ld (de),a : inc hl : ld a,d : add a,8 : ld d,a : djnz .row
        pop de : pop bc : ret

normal_crtc: db 63,40,46,0x8e,38,0,25,30,0,7,0,0,0x30,0
        ifdef P1SWEEP
test_crtc:   db 63,40,46,0x8e,7,0,3,4,1,7,0,0,0x30,0
cases:
        ; R9=6 R5=3 gives 119 lines, incompatible with stride 17.
        ; R9=7 uses the same R5 list for comparison.
        geometry 1,2,4416,3377,2240,2176,3
        geometry 1,3,4544,2673,2304,2240,3
        geometry 1,4,4672,1649,2368,2304,3
        geometry 1,5,4800,3953,2432,2368,3
        geometry 1,0,7232,5105,3648,3584,6
        geometry 1,1,7360,433,3712,3648,6
        geometry 1,2,7488,881,3776,3712,6
        geometry 1,4,7744,6833,3904,3840,6
        geometry 1,5,7872,7409,3968,3904,6
        geometry 1,6,8000,2353,4032,3968,6
        geometry 1,7,8128,3825,4096,4032,6
        geometry 1,8,8256,1457,4160,4096,6
        geometry 1,9,8384,5425,4224,4160,6
        geometry 1,0,8256,1457,4160,4096,7
        geometry 1,1,8384,5425,4224,4160,7
        geometry 1,2,8512,3505,4288,4224,7
        geometry 1,4,8768,6705,4416,4352,7
        geometry 1,5,8896,5233,4480,4416,7
        geometry 1,6,9024,3185,4544,4480,7
        geometry 1,7,9152,7537,4608,4544,7
        geometry 1,8,9280,4913,4672,4608,7
        geometry 1,9,9408,6641,4736,4672,7
        else
        ifdef P1R96
test_crtc:   db 63,40,46,0x8e,7,0,3,4,0,6,0,0,0x30,0
cases:
        geometry 1,0,7232,5105,3648,3584,WINDOW
        geometry 1,1,7360,433,3712,3648,WINDOW
        geometry 3,0,4160,1713,2112,2048,WINDOW
        geometry 3,1,4288,1009,2176,2112,WINDOW
        else
test_crtc:   db 63,40,46,0x8e,7,8,3,4,0,7,0,0,0x30,0

cases:
        geometry 1,0,8256,1457,4160,4096,WINDOW
        geometry 1,8,9280,4913,4672,4608,WINDOW
        geometry 3,0,4672,1649,2368,2304,WINDOW
        geometry 3,8,5696,5361,2880,2816,WINDOW
        endif
        endif
results: defs 4*WINDOW,0
repeated: defs 3*WINDOW,0
anchor_a: dw 0
anchor_b: dw 0
control_failed: db 0
repeat_failed: db 0
s1_phase: db 0

labels:
        dw 0xc000 : db "PLUS STATUS2 BITS 5 7 0 - EXTRA LINE",0
        dw 0xc000+2*80 : db "CONTROL:        REPEAT:",0
        dw 0xc000+3*80 : db "C0",0
        dw 0xc000+3*80+11 : db "0",0
        dw 0xc000+3*80+73 : db "63 NXT",0
        dw 0xc000+4*80 : db "R8 1 R5 0 R9 7",0
        dw 0xc000+5*80 : db "EXTRA  B5",0
        dw 0xc000+6*80 : db "EXTRA  B7",0
        dw 0xc000+7*80 : db "EXTRA  B0",0
        dw 0xc000+9*80 : db "R8 1 R5 8 R9 7",0
        dw 0xc000+10*80 : db "EXTRA  B5",0
        dw 0xc000+11*80 : db "EXTRA  B7",0
        dw 0xc000+12*80 : db "EXTRA  B0",0
        dw 0xc000+14*80 : db "R8 3 R5 0 R9 7",0
        dw 0xc000+15*80 : db "EXTRA  B5",0
        dw 0xc000+16*80 : db "EXTRA  B7",0
        dw 0xc000+17*80 : db "EXTRA  B0",0
        dw 0xc000+19*80 : db "R8 3 R5 8 R9 7",0
        dw 0xc000+20*80 : db "EXTRA  B5",0
        dw 0xc000+21*80 : db "EXTRA  B7",0
        dw 0xc000+22*80 : db "EXTRA  B0",0
        dw 0xc000+24*80 : db "AMSTRAD CPC CRTC COMPENDIUM BY LONGSHOT - CC BY-NC-ND",0
        dw 0
ok_text: db "OK",0
fail_text: db "FAIL",0
result_rows:
        dw 0xc000+5*80+11,0xc000+10*80+11,0xc000+15*80+11,0xc000+20*80+11,0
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
    db 0,0,0,0,0,0,0,0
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

; Existing edge-probe wait helper: DE microseconds, excluding CALL.
wait_usec:
        ld hl,.tail
        ld b,0
        ld a,e : and 7 : ld c,a : or a : sbc hl,bc
        srl d : rr e
        srl d : rr e
        srl d : rr e
        dec de : dec de : dec de : dec de : dec de
        nop
.loop:  dec de : ld a,d : or e : nop : jp nz,.loop
        jp (hl)
        defs 7,0
.tail:  ret
; P1 V3. Same test CRTC and 17-character loop as P1. A has two
; contiguous periods for a raw comparison. B starts independently.
; Report offsets in sample units, starting at zero, FFFF if absent.
diagnose:
        di : ld sp,0xbff0
        ld bc,0x7f8e : out (c),c
        ld bc,0x7fc0 : out (c),c
        ld bc,0xf782 : out (c),c
        ld hl,0xc000 : ld de,0xc001 : ld bc,0x3fff : ld (hl),0 : ldir
        ld hl,test_crtc : call set_crtc
        ld ix,cases
        ld hl,0xc000 : ld (rowptr),hl
        ld hl,header : call label_line
        ld hl,legend : call label_line
        ld a,(results-cases)/Case : ld (remaining),a
.case:
        ifdef P1SWEEP
        ld bc,0xbc09 : out (c),c
        ld b,0xbd : ld a,(ix+Case.window_bytes) : out (c),a
        endif
        ld bc,0xbc05 : out (c),c
        ld b,0xbd : ld a,(ix+Case.r5) : out (c),a
        ld bc,0xbc08 : out (c),c
        ld b,0xbd : ld a,(ix+Case.r8) : out (c),a
        ld de,30000 : call wait_usec
        ld hl,results : ld de,results+1 : ld bc,2*WINDOW-1
        ld (hl),0 : ldir
        ; Compare N consecutive pairs N samples apart, before reusing BUFFER.
        ld bc,0xbc03 : out (c),c
        call length_n
        add hl,hl : ex de,hl
        ld bc,0xbf00 : ld hl,BUFFER
        call sample_loop
        call length_n
        ld b,h : ld c,l
        ld de,BUFFER : add hl,de
        ld iy,0
.period:
        ld a,(de) : xor (hl) : and 0xa1 : jr z,.same
        inc iy
.same:  inc hl : inc de : dec bc : ld a,b : or c : jr nz,.period
        ld (period_bad),iy
        ifdef P1SWEEP
        ; One line per case. Latch either anchor failure until report_window.
        xor a : ld (control_failed),a
        ld iy,results : call extract
        ld c,3 : call capture
        ld iy,results+WINDOW : call extract
        else
        call lead
        ld hl,pass_a : call print_string
        ld iy,results : call report_pass
        ld a,(control_failed) : ld (bad_a),a
        ld c,3 : call capture
        call lead
        ld hl,pass_b : call print_string
        ld iy,results+WINDOW : call report_pass
        endif
        ld c,2 : call capture
        call report_s1
        call report_window
        ifndef P1SWEEP
        call new_line
        endif
        ld de,Case : add ix,de
        ld hl,remaining : dec (hl) : jp nz,.case
        ld hl,footer : call label_line
        ld hl,normal_crtc : call set_crtc
        ld bc,0x7f8e : out (c),c
        ld bc,0x7f00 : out (c),c : ld a,0x54 : out (c),a
        inc c : out (c),c : ld a,0x4b : out (c),a
        ld c,0x10 : out (c),c : ld a,0x54 : out (c),a
        ld a,0x80 : ld (0xbf01),a
        halt
        jr $
length_n:
        ld l,(ix+Case.count) : ld h,(ix+Case.count+1) : ret
        ifndef P1SWEEP
lead:
        call new_line
        ld a,(ix+Case.r8) : call nibble : inc de : inc de
        ld a,(ix+Case.r5) : call nibble : inc de : inc de
        call length_n : jp word_space
report_pass:
        push de
        ld hl,0xffff : ld (hit1),hl : ld (hit2),hl : ld (hit3),hl
        call length_n
        ld b,h : ld c,l : ld hl,BUFFER : ld de,0
.scan:  bit 0,(hl) : jr nz,.advance
        inc de : ld a,d : or a : jr nz,.advance
        ld a,e : cp 1 : jr nz,.second
        ld (hit1),hl : jr .advance
.second: cp 2 : jr nz,.third
        ld (hit2),hl : jr .advance
.third: cp 3 : jr nz,.advance
        ld (hit3),hl
.advance:
        inc hl : dec bc : ld a,b : or c : jr nz,.scan
        ex de,hl : pop de
        push hl : call word_space
        ld hl,(hit1) : call offset_hex
        ld hl,(hit2) : call offset_hex
        ld hl,(hit3) : call offset_hex
        ld hl,(hit2) : ld bc,(hit1) : ld a,h : cp 0xff : jr z,.gap
        or a : sbc hl,bc
.gap:   call word_space
        pop hl
        push de
        xor a : ld (control_failed),a
        ld a,h : or a : call nz,control_bad
        ld a,h : or a : call z,extract
        pop de
        ld a,(control_failed) : or a : ld hl,invalid : jp nz,print_string
        ld hl,anchored : jp print_string
offset_hex:
        ld a,h : cp 0xff : jr z,word_space
        sub high BUFFER : ld h,a
word_space:
        ld a,h : call byte_hex : ld a,l : call byte_hex : inc de : ret
byte_hex:
        push af : rrca : rrca : rrca : rrca : call nibble : pop af
        endif
nibble:
        and 15 : add a,48 : cp 58 : jr c,.emit
        add a,7
.emit:  push hl : call glyph : pop hl : inc de : ret

report_s1:
        ld a,0xff : ld (s1_phase),a
        ld iy,0 : ld de,0
        call length_n : ld b,h : ld c,l : ld hl,BUFFER
.scan:  bit 0,(hl) : jr z,.advance
        inc de
        ld a,(s1_phase) : cp 0xff : jr nz,.compare
        ld a,l : and 63 : ld (s1_phase),a
.compare:
        ld a,(s1_phase) : xor l : and 63 : jr z,.advance
        inc iy
.advance:
        inc hl : dec bc : ld a,b : or c : jr nz,.scan
        ld (s1_count),de : ld (s1_bad),iy
        ifdef P1SWEEP
        ret
report_window:
        ld a,(control_failed) : or a : jr nz,.invalid
        else
        ld hl,s1_label : call label_line
        ld hl,(s1_count) : call word_space
        ld l,(ix+Case.lines) : ld h,(ix+Case.lines+1) : call word_space
        ld hl,phase_label : call print_string
        ld a,(s1_phase) : call byte_hex
        ld hl,drift_label : call print_string
        ld hl,(s1_bad) : call word_space
        ld hl,period_label : call print_string
        ld hl,(period_bad) : jp word_space

report_window:
        ld a,(bad_a) : ld b,a : ld a,(control_failed) : or b : jr nz,.invalid
        endif
        ld hl,(period_bad) : ld de,(s1_bad) : ld a,h : or l : or d : or e : jr nz,.invalid
        ld hl,(s1_count) : ld e,(ix+Case.lines) : ld d,(ix+Case.lines+1)
        or a : sbc hl,de : jr nz,.invalid
        ld hl,results : ld de,results+WINDOW : ld b,WINDOW
.compare:
        ld a,(de) : xor (hl) : and 0xa1 : jr nz,.mismatch
        inc de : inc hl : djnz .compare
        ld hl,valid : call case_line
        ld hl,results : ld b,WINDOW
.loop:  ld a,(hl) : and 0x80 : rlca : rlca : rlca : ld c,a
        ld a,(hl) : and 0x20 : rrca : rrca : rrca : rrca : or c : ld c,a
        ld a,(hl) : and 1 : or c : call nibble
        inc hl : djnz .loop
        ret
.mismatch:
        ld hl,different : jr case_line
.invalid:
        ld hl,invalid
case_line:
        ifdef P1SWEEP
        push hl : call new_line
        ld a,(ix+Case.window_bytes) : call nibble : inc de : inc de
        ld a,(ix+Case.r5) : call nibble : inc de : inc de
        pop hl : jp print_string
        endif
label_line:
        push hl : call new_line : pop hl : jp print_string
new_line:
        ld hl,(rowptr) : ld d,h : ld e,l
        ld bc,80 : add hl,bc : ld (rowptr),hl : ret

        ifdef P1SWEEP
header: db "P1 SWEEP   R8 1   PLUS STATUS2   LAST DIGIT IS NXT",0
legend: db "R9 R5    EXTRA C0 TO C63 THEN NXT",0
valid: db "OK ",0
invalid: db "INVALID",0
different: db "REPEAT DIFF",0
footer: db "DONE   EXTRA DIGIT 4XB7 2XB5 1XB0   PHOTO FULL SCREEN",0
rowptr: dw 0
        else
header:
        ifdef P1R96
        db "P1 R9 6"
        else
        db "P1 V3"
        endif
        db "  PLUS STATUS2  HEX   SAMPLES FROM ZERO   FFFF ABSENT",0
legend: db "R8 R5 N    RUN LOW  POS1 POS2 POS3 GAP  ANCHORS",0
pass_a: db " A  ",0
pass_b: db " B  ",0
invalid: db "INVALID",0
anchored: db "OK",0
s1_label: db "S1 SEEN EXP    ",0
phase_label: db " PHASE ",0
drift_label: db " DRIFT ",0
period_label: db " PERIOD DIFF ",0
valid: db "OK EXTRA ",0
different: db "INVALID - REPEAT DIFF",0
footer: db "DONE   EXTRA DIGIT = 4XB7 2XB5 1XB0   LAST IS NXT   PHOTO FULL SCREEN",0
rowptr: dw 0
hit1: dw 0
hit2: dw 0
hit3: dw 0
        endif
period_bad: dw 0
s1_count: dw 0
s1_bad: dw 0
remaining: db 0
        ifndef P1SWEEP
bad_a: db 0
        endif
        assert $ < STAGE
        ent
image_end:
        ASSERT image_end-loader <= 0x1000
        defs 16384-$,0
