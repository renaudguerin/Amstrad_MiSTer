; The guest of Disks 6 and 7: timing, the lock on VSYNC, sequencing, keys and page.
; crtc_probe6.asm and crtc_probe7.asm set DISK and PASSES, include this file, add their
; trials and end with crtc_row_probe_data.inc. Both binaries must keep their hashes, so
; the order of the bytes matters.
; Technical information sourced from the Amstrad CPC CRTC Compendium by
; Longshot (CC BY-NC-ND), French v1.11, sections 7.2, 19.5.2 and 21.3.
;
; It loads at &1000. Interrupts are off, except for one instruction in the HSYNC trials
; of Disk 6. Timing macros and `sync` are those of Disk 3, so a rerun of a D10 trial
; repeats its writes on the same characters.
;
; T is the microsecond at which the next instruction starts, from line 0 of row 30.
;   OUT (C),r  starting at T lands inside character T-1 (T+2 less the offset of 3)
;   OUTI       starting at T has its strobe across the end of character T
;   IN A,(C)   starting at T ends its read inside character T
    org 0x1000
    jp start
repeats:     db PASSES              ; &1003. 1 to 16. The simulation changes these.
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

    macro row routine,name
        db low routine,high routine,name,0
    endm
