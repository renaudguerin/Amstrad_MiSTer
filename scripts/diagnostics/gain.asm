; GAIN: what does a classic Gate Array do with an I/O read at one of its addresses?
; Photographed on a CPC 6128 (CRTC 1) and a CPC 464 (CRTC 0) on 24 December 2026 (GA-READ-BUS).
; Replayed by sim/classic_ga_read_test.cpp. gain.sha256 holds the digest of the
; program that ran.
;
; &74xx and &76xx select the Gate Array (A15=0, A14=1) and PPI port A or C (A11=0).
; The Madness Demo reads PPI port C at &76xx. Load and entry &1000. Reset to leave.
; Port C stays below &10: tape motor and tape output off, PSG inactive (BDIR=BC1=0).
; Port A is an output, and the PSG never drives it.
    device noslot64k
    org #1000

TXT_OUTPUT  equ #bb5a
TXT_LOCATE  equ #bb75
TXT_PEN     equ #bb90
SCR_MODE    equ #bc0e

BLACK   equ #54
WHITE   equ #4b
BLUE    equ #55
YELLOW  equ #4a

    macro portc value
        ld bc,#f600+value
        out (c),c
    endm
    macro select74 pen          ; as the demo: PPI port A and the pen select
        ld bc,#7400+pen
        out (c),c
    endm
    macro read76 pen            ; as the demo: B=&76, C=pen, IN A,(C)
        ld bc,#7600+pen
        in a,(c)
    endm
    macro ink colour            ; to whatever pen is selected
        ld bc,#7f00+colour
        out (c),c
    endm
    macro pen7f pen
        ld bc,#7f00+pen
        out (c),c
    endm

start:
    xor a
    ld bc,#fa7e                 ; floppy motor off
    out (c),a
    call SCR_MODE
    ld hl,screen
print:
    ld a,(hl)
    inc hl
    cp #ff
    jr z,values
    push hl
    call TXT_OUTPUT
    pop hl
    jr print

values:                         ; the bytes the CPU gets, read once for the last line
    di
    ld bc,#f782                 ; A output, B input, C output. Clears A and C
    out (c),c
    portc 1
    ld bc,#f602
    in a,(c)
    ld (got),a
    portc 3
    read76 4
    ld (got+1),a
    portc 8
    read76 7
    ld (got+2),a
    portc 0
    pen7f 0
    ei
    ld hl,got
    ld b,3
.next:
    push bc
    push hl
    ld a,' '
    call TXT_OUTPUT
    pop hl
    ld a,(hl)
    push hl
    push af
    rrca
    rrca
    rrca
    rrca
    call digit
    pop af
    call digit
    pop hl
    inc hl
    pop bc
    djnz .next

    di                          ; the firmware no longer touches inks, PPI or PSG
    ld bc,#f782
    out (c),c

frame:                          ; everything below ends before the picture starts
    ld b,#f5
.low:
    in a,(c)
    rra
    jr c,.low
.high:
    in a,(c)
    rra
    jr nc,.high

    ld hl,inks                  ; the same start in every frame
    xor a
    ld b,#7f
.ink:
    ld c,a
    out (c),c
    ld c,(hl)
    out (c),c
    inc hl
    inc a
    cp 17
    jr nz,.ink

; A: control. &74xx selects a pen.
    portc 6
    select74 5
    ink YELLOW
; B: control. The same read at &F6xx, where the Gate Array is not selected.
    portc 1
    select74 2
    ld bc,#f602
    in a,(c)
    ink YELLOW
; C, D: the read under test. The ink goes to the pen that is selected after it.
    portc 3
    select74 4
    read76 4
    ink YELLOW
    portc 8
    select74 7
    read76 7
    ink YELLOW
; E: the read alone. A byte taken as an ink colours pen 9 by itself.
    portc 10
    select74 9
    read76 9
; KEY: &76 written on purpose, and the test ink.
    pen7f 11
    ink #76
    pen7f 12
    ink YELLOW
    pen7f 0
    portc 0
    jp frame

digit:
    and 15
    add a,'0'
    cp '9'+1
    jr c,.out
    add a,7
.out:
    jp TXT_OUTPUT

got:    ds 3
inks:   db BLACK
        ds 14,BLUE
        db WHITE,BLACK          ; pen 15 is the text, 16 the border

    macro at col,row
        db 31,col,row
    endm
    macro box pen,col,row
        db 15,pen
        at col,row
        db 143,143,143
        at col,row+1
        db 143,143,143,15,15
    endm
    macro boxes left,right,row
        box left,11,row
        box right,16,row
    endm

screen:
    db 15,15
    at 1,1
    db "GATE ARRAY READ TEST"
    at 11,3
    db "SEL  PPI"
    at 1,5
    db "A 74 OUT"
    boxes 5,6,5
    at 1,8
    db "B F6 IN"
    boxes 2,1,8
    at 1,11
    db "C 76 IN"
    boxes 4,3,11
    at 1,14
    db "D 76 IN"
    boxes 7,8,14
    at 1,17
    db "E NO INK"
    boxes 9,10,17
    at 1,20
    db "KEY"
    boxes 11,12,20
    at 1,23
    db "OTHER"
    at 11,23
    db 15,13,143,143,143,15,15
    at 16,23
    db 15,14,143,143,143,15,15
    at 1,25
    db "CPU GOT"
    db #ff
finish:
