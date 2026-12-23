; Disk 5: where a Type 1 VSYNC rises and falls on short lines.
; HARDWARE VERIFIED [C1-PROBE-5]: a CPC 6128 ran this program on 23 December 2026.
; crtc_probe5.sha256 is the hash of the binary it ran. sjasmplus warns about
; the empty delays, so use --msg=err.
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND), French v1.11 sections 13.3, 14.2, 16.4.2, 19.7.2.
;
; CALLed from BASIC, which loads it at &4000 and prints RESULTS. Interrupts are
; off while the CRTC timing is changed. The standard registers are back before
; it returns. No alternate register is used.
;
; Time is counted in microseconds, one CRTC character each. T is the character
; in which the next instruction starts, counted from C4/C9/C0=30/0/0.
;   OUT (C),r  starting at T drives its data strobe from character T+2
;   IN r,(C)   starting at T ends its read strobe in character T+3
    org 0x4000
    jp measure                      ; CALL &4000
    ds 4
repeats:    db 2                    ; &4007
first_run:  dw 0                    ; &4008. The simulation splits the runs.
last_run:   dw 0xffff               ; &400A

RESULTS equ 0x7000                  ; 8 bytes a row: first, second, changes
INFO    equ 0x7200                  ; type, R12, status, rows, passes, A5
STACK   equ 0x7f00
LINE    equ 64

    macro delay ticks
    assert (ticks)>=0
    if (ticks)>=56
    ld de,(ticks)-8 : call wait_us
    else
    ds (ticks),0
    endif
    endm
    macro till time                 ; long waits use A, DE and HL
    delay (time)-T
T = time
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
    pop hl
    ld (old_ix),ix : ld (old_iy),iy
    di
    ld (old_sp),sp : ld sp,STACK
    push hl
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
    call normal
    ld de,0xffff : call wait_us     ; three frames for the monitor
    pop hl
    ld ix,(old_ix) : ld iy,(old_iy)
    ld sp,(old_sp)
    ei : jp (hl)

; Eight runs. Each places one opcode in each region, `step` further each time.
one_row:
    ld hl,0 : ld (bits),hl
    ld a,(row.runs) : ld b,a
.next:
    push bc
    ld hl,(run) : ld d,h : ld e,l : inc hl : ld (run),hl
    ld hl,(first_run) : scf : sbc hl,de : jr nc,.skip  ; run < first_run
    ld hl,(last_run) : or a : sbc hl,de : jr c,.skip   ; run > last_run
    ld iy,row.first : call fill
    ld iy,row.second : call fill
    ld hl,0 : ld (bit),hl
    ld hl,.back : push hl
    call lock
    ld hl,(row.program) : jp (hl)
.back:
    ld a,(bit) : rra : ld hl,bits : rl (hl)
    ld a,(bit+1) : rra : inc hl : rl (hl)
.skip:
    ld a,(row.first.step) : ld hl,row.first.offset : add a,(hl) : ld (hl),a
    ld a,(row.second.step) : ld hl,row.second.offset : add a,(hl) : ld (hl),a
    pop bc : djnz .next
    ret

; A region is NOPs around one two-byte opcode, so its length never changes.
fill:
    ld l,(iy+0) : ld h,(iy+1) : ld b,(iy+2) : push hl
.clear:
    ld (hl),0 : inc hl : djnz .clear
    pop hl
    ld e,(iy+5) : ld d,0 : add hl,de
    ld a,(iy+3) : ld (hl),a : inc hl : ld a,(iy+4) : ld (hl),a
    ret

; Keep the first pass and count later differences.
store:
    ld hl,(bits)
    ld a,(repeats) : ld b,a : ld a,(left) : cp b : jr nz,.compare
    ld (ix+0),l : ld (ix+1),h
    ret
.compare:
    ld a,l : cp (ix+0) : jr nz,.changed
    ld a,h : cp (ix+1) : ret z
.changed:
    inc (ix+2) : ret

normal:
    ld hl,geometry : ld bc,0xbc00
.reg:
    out (c),c : inc b : ld a,(hl) : out (c),a
    dec b : inc hl : inc c : ld a,c : cp 10 : jr nz,.reg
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
; Unchanged from Disk 4. The polling loop takes 8 us, so its first high sample
; is 0 to 7 characters late. Three frames remove 4, 2 and 1. One more frame
; reads the parity.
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
    in a,(c) : and 1 : ld (parity),a ; samples at C0=17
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
; Row 0 has one line. R0 is written on C0=0 of row 1. n counts characters from
; that write. Rows have one line, so row r starts at n=(r-1)*(R0+1).
    macro to_n n
    assert ORIGIN+(n)>=T
    ds ORIGIN+(n)-T,0
T = ORIGIN+(n)
    endm
burst:
T = STARTED
    putvar 20,12,7,row.r7
    till 72*LINE-20                 ; only short waits follow
    ld a,(row.w7) : ld e,a
    ld a,(row.r0x) : ld h,a
T = T+10
    put 72,8,9,0
    put 72,22,4,127
    putvar 72,38,8,row.r8
    ld bc,0xbc00 : out (c),c        ; select R0
T = T+7
ORIGIN = 73*LINE
    ld a,(row.r0) : ld c,a
    ld b,0xbd
T = T+7
    to_n -2
    out (c),c                       ; R0 on n=0
    ld bc,0xf500
T = T+7
    to_n 7
burst_first:                        ; IN A,(C) reads on n=10+offset
    ds 9,0
T = T+11
    ld bc,0xbc07 : out (c),c
    inc b : out (c),e               ; R7 on n=28
    ld bc,0xf500
T = T+15
    to_n 39
burst_second:                       ; IN E,(C) reads on n=42+offset
    ds 41,0
T = T+43
    ld bc,0xbc00 : out (c),c : inc b
T = T+8
    to_n 94
    out (c),h                       ; R0 on n=96. This line ends on n=127
    ld c,63
T = T+6
    to_n 128
    out (c),c                       ; R0=63 on C0=2 of line 75
    ld (bit),a : ld a,e : ld (bit+1),a
T = T+13
    putvar 76,20,4,row.r4x          ; the frame ends with line 78
    put 77,30,8,0
    put 79,8,9,7
    put 79,22,4,38
    put 79,36,7,30
    ret

; An ordinary VSYNC. It starts on line 312 and lasts 16 lines. The same 40
; positions, from C0=60 of the line before, cover both starts and both ends.
natural:
T = STARTED
    put 80,20,8,1
    till 311*LINE+57-3
    ld bc,0xf500
T = T+3
natural_first:
    ds 41,0
    ld (bit),a
T = T+43+4
    till 327*LINE+57-3
    ld bc,0xf500
T = T+3
natural_second:
    ds 41,0
    ld a,e : ld (bit+1),a
T = T+43+5
    put 340,20,8,0
    ret

; Disk 4 rows 24 to 28 with eight write positions. The even pulse ends 16 lines
; after C0=32 of line 312. One read on line 329 shows whether R7=32 started one.
sweep:
T = STARTED
    put 80,20,8,1
    put 320,12,8,0
    till 328*LINE+26-10
    ld bc,0xbc07 : out (c),c
    ld bc,0xbd20
T = T+10
sweep_first:                        ; OUT (C),C lands on C0=28+offset
    ds 9,0
T = T+11
    till 329*LINE+20
    ld bc,0xf500
T = T+3
sweep_second:
    ds 9,0
    ld a,e : ld (bit+1),a
T = T+11+5
    put 346,20,7,30
    ret

; Each row makes eight runs. Both reads move one character later each time. The
; fields are those of `row`. `even` 1 selects an even interlaced frame.
ROWS equ 20
    ; R0=`r0` for 96 characters. R7=`match`, then R7=`again` on n=28. The second
    ; read starts on n=42+`skip`. The complete lines and one last line fill 128.
    macro short even,r8,r0,match,again,skip
    db 8 : dw burst
    dw burst_first : db 9 : dw 0x78ed : db 0,1          ; IN A,(C)
    dw burst_second : db 41 : dw 0x58ed : db skip,1     ; IN E,(C)
    db even,r8,match,r0,again
    db 127-96/((r0)+1)*((r0)+1),96/((r0)+1)+5
    endm
    ; An ordinary pulse, read from `skip` characters after C0=60.
    macro ordinary even,skip
    db 8 : dw natural
    dw natural_first : db 41 : dw 0x78ed : db skip,1
    dw natural_second : db 41 : dw 0x58ed : db skip,1
    db even,1,13,63,120,63,6
    endm
rows:
    short 1,1,0,13,120,0            ; 00 R0=0, even, odd, and even with R8=0
    short 0,1,0,13,120,0
    short 1,0,0,13,120,0
    short 1,1,1,7,120,0             ; 03 R0=1, even and odd
    short 0,1,1,7,120,0
    short 1,1,2,5,120,16            ; 05 R0=2
    short 0,1,2,5,120,16
    short 1,1,3,4,120,32            ; 07 R0=3
    short 0,1,3,4,120,32
    short 1,1,0,13,46,0             ; 09 R0=0, a second match 33 to 35 rows later
    short 1,1,0,13,47,0
    short 1,1,0,13,48,0
    short 0,1,0,13,46,0             ; 12 the same, odd
    short 0,1,0,13,47,0
    short 1,1,42,2,2,20             ; 14 R0=42 and 43
    short 1,1,43,2,2,20
    short 0,1,43,2,2,0
    ordinary 1,32                   ; 17 R0=63, even and odd
    ordinary 0,0
    db 8 : dw sweep                 ; 19 R0=63, R7=32 at C0=28 to 35
    dw sweep_first : db 9 : dw 0x49ed : db 0,1          ; OUT (C),C
    dw sweep_second : db 9 : dw 0x58ed : db 0,0
    db 1,0,13,63,120,0,0
    db 0

left:       db 0
run:        dw 0
bits:       dw 0
bit:        dw 0
parity:     db 0
old_sp:     dw 0
old_ix:     dw 0
old_iy:     dw 0
row:
.runs:      db 0
.program:   dw 0
.first:     dw 0 : db 0 : dw 0      ; region, bytes, opcode
.first.offset: db 0
.first.step:   db 0
.second:    dw 0 : db 0 : dw 0
.second.offset: db 0
.second.step:   db 0
.want:      db 0                    ; parity sample: 1 selects an even stimulus
.r8:        db 0
.r7:        db 0
.r0:        db 0
.w7:        db 0
.r0x:       db 0
.r4x:       db 0
ROW_BYTES   equ $-row
    assert $ < RESULTS
