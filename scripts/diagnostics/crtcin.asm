; CRTCIN: which byte does a classic CRTC take when the CPU READS one of its write ports?
; Photographed on two CPC 6128s, CRTC 0 and CRTC 1, on 24 December 2026
; (BOARD-CRTC-READ-BUS). Replayed by sim/classic_crtc_read_test.cpp. crtcin.sha256
; holds the digest of the program that ran.
;
; &B4xx selects the CRTC (A14=0, RS=0, R/W=write) and PPI port A.
; &B5xx selects the CRTC (A14=0, RS=1, R/W=write) and PPI port B.
; &BDxx selects the CRTC alone: nothing drives the bus during the read.
; IN A,(n) is tested apart: ACCC 4.4.2 p.25 says that it sends A to the CRTC.
; GOT is what the CPU read, REG the selected register afterwards and VAR the bits of
; either that changed over 64 passes. KEEP and BUS are the REG expected if the read
; does nothing, and if the CRTC takes the byte on the bus.
; Load and entry &1000. Reset to leave.
; Only R14 and R15 (cursor address) are ever written. PPI: A output, B input, C output 0,
; so the PSG is inactive and the tape motor is off. Port B is never written.
    device noslot64k
    org #1000

TXT_OUTPUT  equ #bb5a
SCR_MODE    equ #bc0e
ROWS        equ 12
PASSES      equ 64
M14         equ #15             ; markers: not 00, FF, 0E, 0F, B4 or B5
M15         equ #33

    macro crtcsel reg
        ld bc,#bc00+reg
        out (c),c
    endm
    macro crtcwrite reg,value
        crtcsel reg
        ld bc,#bd00+value
        out (c),c
    endm
    macro porta value
        ld bc,#f400+value
        out (c),c
    endm
    macro input high            ; IN A,(C), B = high byte of the port
        ld bc,high*256
        in a,(c)
        ld (hl),a
        inc hl
    endm
    macro inputn high           ; IN A,(n), A = high byte of the port
        ld a,high
        in a,(0)
        ld (hl),a
        inc hl
    endm
    macro noread
        ld (hl),0
        inc hl
    endm

start:
    xor a
    ld bc,#fa7e                 ; floppy motor off
    out (c),a
    ld a,1
    call SCR_MODE

    di                          ; no firmware until all passes are done
    ld bc,#f782
    out (c),c
    crtcsel 12                  ; R12 reads back on Type 0 only
    ld b,#bf
    in a,(c)
    ld (r12),a

    ld a,PASSES
pass:
    push af
    ld b,#f5                    ; start just after a VSYNC, so B.0 stays 0
.low:
    in a,(c)
    rra
    jr c,.low
.high:
    in a,(c)
    rra
    jr nc,.high
.end:
    in a,(c)
    rra
    jr c,.end

    ld hl,current
    ld e,#5a                    ; a byte that no other rule gives
    crtcwrite 14,M14
    crtcwrite 15,M15
; 1, 2: controls, normal selects
    crtcsel 14
    noread
    input #bf
    crtcsel 15
    noread
    input #bf
; 3: control, a WRITE at &B4xx reaches the CRTC
    crtcsel 14
    noread
    ld bc,#b40f
    out (c),c
    input #bf
; 4: control, the same read of port A where the CRTC is not selected
    porta 15
    crtcsel 14
    input #f4
    input #bf
; 5, 6: the select under test, both ways round
    crtcsel 14
    input #b4
    input #bf
    porta 14
    crtcsel 15
    input #b4
    input #bf
; 7: the same as 5 with IN A,(n). A would select &14, which has no register
    porta 15
    crtcsel 14
    inputn #b4
    input #bf
; 8: control, port B where the CRTC is not selected
    crtcsel 15
    input #f5
    input #bf
; 9, 10: the register write under test. R15 is selected
    input #b5
    input #bf
    crtcwrite 15,M15
    inputn #b5
    input #bf
; 11, 12: the same with nothing driving the bus
    crtcwrite 15,M15
    input #bd
    input #bf
    crtcwrite 15,M15
    inputn #bd
    input #bf
    porta 0

    pop af
    push af
    cp PASSES
    jr nz,.compare
    ld hl,current               ; first pass: the reference
    ld de,first
    ld bc,ROWS*2
    ldir
.compare:
    ld hl,current
    ld de,first
    ld ix,changed
    ld b,ROWS*2
.byte:
    ld a,(de)
    xor (hl)
    or (ix+0)
    ld (ix+0),a
    inc hl
    inc de
    inc ix
    djnz .byte
    pop af
    dec a
    jp nz,pass
    crtcwrite 14,0
    crtcwrite 15,0
    ei

    ld hl,title
    call print
    ld a,(r12)
    call hex
    ld hl,type0
    ld a,(r12)
    or a
    jr nz,.type
    ld hl,type1
.type:
    call print
    ld hl,heads
    call print
    ld ix,current
    ld iy,changed
    ld hl,labels
    ld b,ROWS
row:
    push bc
    call print                  ; label
    ld a,(hl)                   ; does the row have a read?
    inc hl
    or a
    jr z,.none
    ld a,(ix+0)
    call hex
    jr .reg
.none:
    push hl
    ld hl,dashes
    call print
    pop hl
.reg:
    call space3
    ld a,(ix+1)
    call hex
    call space3
    ld a,(iy+0)
    or (iy+1)
    call hex
    call print                  ; the two expected values
    ld de,2
    add ix,de
    add iy,de
    pop bc
    djnz row
    ld hl,footer
    call print
    di
.stop:
    jr .stop

print:                          ; HL to the byte after FF
    ld a,(hl)
    inc hl
    cp #ff
    ret z
    call TXT_OUTPUT             ; preserves all registers
    jr print
space3:
    ld a,' '
    call TXT_OUTPUT
    call TXT_OUTPUT
    jp TXT_OUTPUT
hex:
    push af
    rrca
    rrca
    rrca
    rrca
    call .digit
    pop af
.digit:
    and 15
    add a,'0'
    cp '9'+1
    jr c,.out
    add a,7
.out:
    jp TXT_OUTPUT

title:  db "CRTC READ BUS TEST   R12=",#ff
type0:  db " TYPE 0",13,10,10,#ff
type1:  db " TYPE 1",13,10,10,#ff
heads:  db "               GOT  REG  VAR  KEEP BUS",13,10,10,#ff
dashes: db "--",#ff

    macro label text,read,keep
        db text,#ff,read
        db keep,13,10,#ff
    endm
labels:
    label " 1 SELECT 14   ",0,"   15   15"
    label " 2 SELECT 15   ",0,"   33   33"
    label " 3 OUT B4      ",0,"   33   33"
    label " 4 IN F4       ",1,"   15   15"
    label "*5 IN B4 0F    ",1,"   15   33"
    label "*6 IN B4 0E    ",1,"   33   15"
    label "*7 IN B4 0F N  ",1,"   15   33"
    label " 8 IN F5       ",1,"   33   33"
    label "*9 IN B5       ",1,"   33   =GOT"
    label "10 IN B5 N     ",1,"   33   =GOT"
    label "11 IN BD       ",1,"   33   =GOT"
    label "12 IN BD N     ",1,"   33   =GOT"
footer: db 13,10,"PHOTOGRAPH ALL. RESET TO LEAVE.",#ff

r12:     ds 1
first:   ds ROWS*2
current: ds ROWS*2
changed: ds ROWS*2
