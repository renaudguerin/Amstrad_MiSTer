; Disk 4: Type 1 VSYNC start, length and matches during a pulse at R0=0.
; HARDWARE VERIFIED [C1-PROBE-4]: a CPC 6128 ran this program on 23 December 2026.
; crtc_probe4.sha256 is the hash of the binary it ran. sjasmplus warns about
; the empty delays, so use --msg=err.
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND), French v1.11 sections 13.3, 14.2, 16.4.2, 19.7.2.
;
; CALLed from BASIC, which loads it at &4000 and prints RESULTS. Interrupts are
; off while the CRTC timing is changed. The standard registers are back
; before RET. No alternate register is used, so the firmware state is untouched.
;
; Time is counted in microseconds, one CRTC character each. T is the character
; in which the next instruction starts, counted from C4/C9/C0=30/0/0.
;   OUT (C),r  starting at T drives its data strobe from character T+2
;   IN A,(C)   starting at T ends its read strobe in character T+3
;   IN A,(n)   starting at T ends its read strobe in character T+2
;   INI        starting at T ends its read strobe in character T+3
    org 0x4000
    jp measure                      ; CALL &4000
    jp scope                        ; CALL &4003, pattern number in (pattern)
pattern:    db 1                    ; &4006
repeats:    db 2                    ; &4007
first_run:  dw 0                    ; &4008. The simulation splits the runs.
last_run:   dw 0xffff               ; &400A

RESULTS equ 0x7000                  ; 8 bytes a row: reads, 0, mask, changes, 0
INFO    equ 0x7200                  ; type, R12, status, rows, passes, A5, relocks
STACK   equ 0x7f00
LINE    equ 64
SIXTEEN equ 8+16*32-1+5+3           ; `sixteen` in us, without its CALL
KEY_ROW equ 5+8+8+5+1+7+6+6+7+7+3   ; `key_row` in us, with its CALL

    macro delay ticks
    assert (ticks)>=0
    if (ticks)>=56
    ld de,(ticks)-8 : call wait_us
    else
    ds (ticks),0
    endif
    endm
    macro till time                 ; long waits use DE and HL
    delay (time)-T
T = time
    endm
    macro nops until                ; keeps every register
    assert (until)>=T
    ds (until)-T,0
T = until
    endm
; Select a register and write it. The data lands at line, c0.
    macro put line,c0,index,value
    till (line)*LINE+(c0)-12
    ld bc,0xbc00+index : out (c),c
    ld bc,0xbd00+value : out (c),c
T = T+14
    endm
    macro putvar line,c0,index,address
    till (line)*LINE+(c0)-14
    ld bc,0xbc00+index : out (c),c
    inc b : ld a,(address) : out (c),a
T = T+16
    endm

; ---------------------------------------------------------------- sequencing
measure:
    call enter
    call identify
    ld hl,RESULTS : ld de,RESULTS+1 : ld bc,0x1ff : ld (hl),0 : ldir
    ld a,(repeats) : ld (left),a
.pass:
    ld ix,RESULTS
    ld hl,0 : ld (run),hl
    ld hl,rows
.row:
    ld a,(hl) : or a : jr z,.passed ; number of runs
    ld de,row : ld bc,ROW_BYTES : ldir
    push hl
    call one_row
    call store
    ld de,8 : add ix,de
    pop hl
    jr .row
.passed:
    ld hl,left : dec (hl) : jr nz,.pass
    ld a,ROWS : ld (INFO+3),a
    ld a,(repeats) : ld (INFO+4),a
    ld a,0xa5 : ld (INFO+5),a
leave:
    call normal
    ld de,0xffff : call wait_us     ; three frames for the monitor
    ld ix,(old_ix) : ld iy,(old_iy)
    ld sp,(old_sp)
    ei : ret

enter:
    pop hl
    ld (old_ix),ix : ld (old_iy),iy
    di
    ld (old_sp),sp : ld sp,STACK
    jp (hl)

; One run, or eight with the opcode one microsecond later each time.
one_row:
    xor a : ld (bits),a
    ld h,a : ld l,a : ld (mask),hl
    ld a,(row.runs) : ld b,a
.next:
    push bc
    ld hl,(run) : ld d,h : ld e,l : inc hl : ld (run),hl
    ld hl,(first_run) : scf : sbc hl,de : jr nc,.skip  ; run < first_run
    ld hl,(last_run) : or a : sbc hl,de : jr c,.skip   ; run > last_run
    ; Fill the region with NOPs and place the opcode.
    ld hl,(row.region) : ld a,(row.bytes) : ld b,a
.clear:
    ld (hl),0 : inc hl : djnz .clear
    ld hl,(row.region) : ld a,(row.offset) : ld e,a : ld d,0 : add hl,de
    ld de,(row.opcode) : ld (hl),e : inc hl : ld (hl),d
    xor a : ld (bit),a
    ld hl,.back : push hl
    call lock
    ld hl,(row.program) : jp (hl)
.back:
    ld a,(bit) : rra : ld hl,bits : rl (hl)
.skip:
    ld hl,row.offset : inc (hl)
    pop bc : djnz .next
    ret

; Keep the first pass and count later differences.
store:
    ld a,(repeats) : ld b,a : ld a,(left) : cp b : jr nz,.compare
    ld a,(bits) : ld (ix+0),a
    ld hl,(mask) : ld (ix+2),l : ld (ix+3),h
    ret
.compare:
    ld a,(bits) : cp (ix+0) : jr nz,.changed
    ld hl,(mask) : ld a,l : cp (ix+2) : jr nz,.changed
    ld a,h : cp (ix+3) : ret z
.changed:
    inc (ix+4) : ret

normal:
    ld hl,geometry : ld bc,0xbc00
.reg:
    out (c),c : inc b : ld a,(hl) : out (c),a
    dec b : inc hl : inc c : ld a,c : cp 10 : jr nz,.reg
    ld bc,0xef00 : out (c),c
    ret
geometry: db 63,40,46,0x8e,38,0,25,30,0,7

; Read R12 back, then the status port (ACCC 21.3 pp.246-247, 28.1.9 p.293).
identify:
    ld bc,0xbc0c : out (c),c
    ld b,0xbf : in a,(c) : ld (INFO+1),a : ld e,a
    ld b,0xbe : in a,(c) : ld (INFO+2),a : ld d,a
    ld a,e : cp 0x30 : jr nz,.not0
    cp d : ld a,'3' : jr z,.found
    ld a,'0' : jr .found
.not0:
    or a : ld a,'?' : jr nz,.found
    ld a,d : and 0x9f : ld a,'2' : jr nz,.found
    ld a,'1'
.found:
    ld (INFO),a : ret


; ---------------------------------------------------------------------- lock
; The polling loop takes 8 us, so its first high sample is 0 to 7 characters
; late. Three frames remove 4, 2 and 1. One more frame reads the parity.
    macro halve weight,from
    delay 312*LINE-(weight)-3-(from)
    ld b,0xf5 : in a,(c)            ; LD B is 2 us, counted below
    rra
    jr c,.taken
    ds (weight)+1,0
.taken:
    endm
lock:
    ld b,0xf5
.low:
    in a,(c) : rra : jr c,.low
.high:
    in a,(c) : rra : jr nc,.high
    ; Now at u+4. Each step leaves u reduced, at u+5.
.s4: halve 4,4+2
.s2: halve 2,5+2
.s1: halve 1,5+2
T = 5
    ; R8=1 from row 1 to the next VSYNC. It starts at C0=0 in an odd frame
    ; and at C0=32 in an even one (ACCC 19.7.2 p.219). No frame ends with R8=1.
    put 80,20,8,1
    till 312*LINE+14-3
    ld bc,0xf500
T = T+3
    ; IN started at C0=14, so it samples at C0=17.
    in a,(c) : and 1 : ld (parity),a
T = T+4+2+4
    put 313,40,8,0                  ; before an even frame could end
    ld a,(parity) : ld hl,row.want : cp (hl)
T = T+4+3+2
    jr z,.right
T = T+3
    delay 312*LINE+1                ; the next frame has the other parity
.right:
T = T-312*LINE                      ; the wanted frame starts on line 72
    till 2*LINE-3
    ret
STARTED equ 2*LINE+6                ; after LD HL,(row.program) and JP (HL)
wait_us:
    ld hl,.tail : ld b,0 : ld a,e : and 7 : ld c,a : sbc hl,bc
    dup 3
    srl d : rr e
    edup
    dec de : dec de : dec de : dec de : dec de : nop
.loop: dec de : ld a,d : or e : nop : jp nz,.loop
    jp (hl)
    ds 7,0
.tail: ret

; ------------------------------------------------------------------- stimulus
; Row 0 has one line. R0 becomes 0 on C0=0 of row 1, and each character is one
; row from there. n counts characters from that write, so C4=n+1. The first
; write lands on row 12. The pulse starts on row 2, or on row 30 (START rows).
    macro to_n n
    nops ORIGIN+(n)
    endm
    macro stimulus_open line
    put line,8,9,0
    put line,22,4,63
    putvar line,38,8,row.r8
    ld bc,0xbc00 : out (c),c        ; select R0
T = T+7
ORIGIN = ((line)+1)*LINE
    ld de,(row.value1) : ld hl,(row.value2)
T = T+6+5
    ld bc,0xbd00
T = T+3
    to_n -2
    out (c),c                       ; R0=0 on n=0
    dec b : out (c),d : inc b
T = T+10
    to_n 9
    out (c),e                       ; first write on n=11, row 12
T = T+4
    endm
; A 14-character line returns HSYNC to its 64 us grid.
    macro stimulus_close
    to_n 38
    ld bc,0xbc00 : out (c),c
    ld bc,0xbd0d : out (c),c        ; R0=13 on n=50, C0=0 of row 51
    ld c,63
T = T+16
    to_n 64
    out (c),c                       ; R0=63 on C0=2 of row 52
T = T+4
    endm

; Twenty-five characters from the R0 write to the region, then a read inside a
; fixed length of NOPs. HL points to `bit`. INI stores its byte there itself.
    macro direct_middle_read        ; as direct_middle 4 with the read at once
    ld bc,0xef01 : out (c),c
    ld bc,0xf500 : ld a,b
T = T+7+4
    to_n 25
    nop : in a,(c)
T = T+5
    endm
    macro direct_middle spot,cost
    ld bc,0xef01 : out (c),c        ; printer D0 rises on n=18
    ld bc,0xf500 : ld a,b
T = T+7+4
    to_n 25
spot:
    ds 13-(cost)+2,0
T = T+13
    endm
    macro direct_program spot,cost
T = STARTED
    putvar 20,12,7,row.r7
    stimulus_open 72
    direct_middle spot,cost
    stimulus_close
    ld (hl),a
T = T+2
    jp window
    endm
direct_c:   direct_program region_c,4        ; IN A,(C)
direct_n:   direct_program region_n,3        ; IN A,(n)
direct_i:   direct_program region_i,5        ; INI

; The second write moves through a fixed length of NOPs, landing on n=21+offset.
writes:
T = STARTED
    putvar 20,12,7,row.r7
    stimulus_open 72
    dec b : out (c),h : inc b
T = T+6
    to_n 19
writes_region:
    ds 19-4+2,0
T = T+19
    stimulus_close
    ds 2,0
T = T+2
    jp window

; Sixteen samples 32 us apart, on C0=20 and 52 of lines 75 to 82. R4=63 then
; ends the frame, and the next one gets the standard registers on its row 0.
window:
T = T+3
    till 75*LINE+20-3-8-5
    call sixteen
T = T+5+SIXTEEN
    put 84,30,8,0
    put 86,8,9,7
    put 86,22,4,38
    put 86,36,7,30
    ld bc,0xef00 : out (c),c
    ret
sixteen:                            ; first sample 11 us after the first opcode
    ld bc,0xf500 : ld hl,0 : ld d,16
.loop:
    in a,(c) : rra : adc hl,hl
    ds 19,0
    dec d : jr nz,.loop
    ld (mask),hl
    ret

; Control at R0=63. The pulse of an even interlaced frame starts at C0=32 of
; line 312 and ends 16 lines later. R8=0 comes first, so R7=32 is a direct write.
late:
T = STARTED
    put 80,20,8,1
    put 320,12,8,0
    till 328*LINE+30-2-10
    ld bc,0xbc07 : out (c),c
    ld bc,0xbd20
T = T+10
late_region:                        ; C0 = 30+offset
    ds 8+2,0
T = T+12
    till 329*LINE+20-3-8-5
    call sixteen
T = T+5+SIXTEEN
    put 346,20,7,30
    ret

; -------------------------------------------------------------- scope patterns
; The same stimulus once in each 312-line field, as the only VSYNC. Two CRTC
; frames fill the field, so the parity of the stimulus never changes.
; Lines 72 to 148 are its frame, with rows 0 to 54 of one line and 55 to 63 of
; eight. Lines 149 to 383 hold the picture, rows 0 to 28 and R5=3.
scope:
    call enter
    xor a : ld (INFO+6),a
scope_start:
    ld a,(pattern) : dec a : ld l,a : ld h,0
    add hl,hl : ld d,h : ld e,l : add hl,hl : add hl,de ; six bytes each
    ld de,patterns : add hl,de
    ld de,row.want : ld bc,3 : ldir                     ; want, R8, R7
    ld de,row.value1 : ld bc,2 : ldir
    ld hl,bit : ld (row.value2),hl
    call normal
    call lock
T = 2*LINE
    put 20,12,7,2
    put 60,12,6,0
    till 71*LINE+3
scope_field:
    stimulus_open 72
    direct_middle_read
    stimulus_close
    rra : jp nc,scope_lost               ; the pulse must be high on row 30
T = T+4
    put 74,34,8,0
    put 75,20,5,0
    put 77,14,9,7
    ld bc,0xef00 : out (c),c        ; printer D0 low
T = T+7
    put 148,50,6,25
    put 149,16,4,28
    put 149,34,5,3
    put 357,20,6,0
    till 360*LINE
    ld c,0x45 : call key_row
T = T+2+KEY_ROW
    rla : jp nc,scope_quit               ; SPACE
T = T+4
    put 362,20,7,2
    till 382*LINE
    ld bc,0xf500 : in a,(c) : rra : jp c,scope_lost
T = T+11
    till 383*LINE
    jp scope_field
T = T+3-312*LINE
    assert T = 71*LINE+3
scope_lost:                              ; count it, lock again, still accept SPACE
    ld hl,INFO+6 : inc (hl) : jr nz,.again
    dec (hl)
.again:
    ld c,0x45 : call key_row : rla : jp c,scope_start
scope_quit:
    jp leave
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

; Each row runs once, or eight times with the read one character later each time.
; The fields are those of `row`. `even` 1 selects an even interlaced frame.
ROWS equ 29
    ; READS is VSYNC on rows 30 to 37. The first write is R7=`match`.
    macro reads code,space,size,op,offset,even,r8,match
    db 8 : dw code,space : db size : dw op
    db offset,even,r8,2,match,7 : dw bit
    endm
    macro in_c even,r8,match        ; IN A,(C)
    reads direct_c,region_c,11,0x78ed,1,even,r8,match
    endm
    macro in_n even,r8,match        ; IN A,(n) on port &F5
    reads direct_n,region_n,12,0x00db,2,even,r8,match
    endm
    macro ini_ even,r8,match        ; INI
    reads direct_i,region_i,10,0xa2ed,1,even,r8,match
    endm
    ; Two writes with OUT (C),r. The second lands on row `at`.
    macro two even,r7,value1,reg1,at,value2,reg2
    db 1 : dw writes,writes_region : db 17 : dw 0x69ed
    db (at)-22,even,1,r7,value1,reg1,value2,reg2
    endm
    ; R0=63. R7=32 lands on C0=`at` of the last line of the pulse.
    macro last at
    db 1 : dw late,late_region : db 10 : dw 0x49ed
    db (at)-30,1,0,30,0,0,0,0
    endm
rows:
    in_c 1,1,34                     ; 00 GAP
    ini_ 1,1,34
    in_n 1,1,34
    in_c 1,1,35                     ; 03 REF
    ini_ 1,1,35
    in_n 1,1,35
    in_c 1,1,100                    ; 06 END, no match
    in_c 1,0,34                     ; 07 CONT
    in_c 1,0,35                     ; 08 REF, R8=0
    in_c 0,1,34                     ; 09 GAP, odd
    two 1,30,0,14,29,0,8            ; 10 START, even. R8=0 near the start row
    two 1,30,0,14,30,0,8
    two 1,30,0,14,31,0,8
    two 0,30,0,14,29,0,8            ; 13 START, odd
    two 0,30,0,14,30,0,8
    two 0,30,0,14,31,0,8
    two 1,2,34,7,33,0,8             ; 16 CUT. R7=34, then R8=0
    two 1,2,34,7,34,0,8
    two 1,2,34,7,35,0,8
    two 0,2,34,7,34,0,8             ; 19 CUT, odd
    two 1,2,0,8,32,32,7             ; 20 LATE. R8=0, then R7=`at`
    two 1,2,0,8,33,33,7
    two 1,2,0,8,34,34,7
    two 1,2,0,8,35,35,7
    last 30                         ; 24 R0=63
    last 31
    last 32
    last 33
    last 34
    db 0
patterns:                           ; scope: even, R8, R7, first write, its register, 0
    db 1,1,2,34,7,0                 ; gap
    db 1,0,2,34,7,0                 ; continuous
    db 1,1,2,35,7,0                 ; reference
    db 0,1,2,34,7,0                 ; odd frame
    db 1,1,2,100,7,0                ; end

left:       db 0
run:        dw 0
bits:       db 0
bit:        dw 0
mask:       dw 0
parity:     db 0
old_sp:     dw 0
old_ix:     dw 0
old_iy:     dw 0
row:
.runs:      db 0
.program:   dw 0
.region:    dw 0
.bytes:     db 0
.opcode:    dw 0
.offset:    db 0
.want:      db 0                    ; parity sample: 1 selects an even stimulus
.r8:        db 0
.r7:        db 0
.value1:    db 0
.reg1:      db 0
.value2:    db 0
.reg2:      db 0
ROW_BYTES   equ $-row
    assert $ < RESULTS
