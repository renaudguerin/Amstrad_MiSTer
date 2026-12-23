; HARDWARE VERIFIED [C1-RFD-PARITY] original CPC 6128 with CRTC1 (UM6845R) running
; PACK.DSK V2 (rfdtest.dsk, ARM_DELAY=5506) and V1 (RFD1.DSK, ARM_DELAY=5505).
; Evidence: local/captures/crtc1-ctm644-20261221/IMG_4592.MOV (24/24 trial
; frames arm RFD, about six extra rasters of the left bar in row 4 for
; both CASE=0 green control and CASE=1 red test) and IMG_4591.MOV (0/162
; frames arm RFD).
; Technical information sourced from the Amstrad CPC CRTC Compendium
; by Longshot (CC BY-NC-ND), French v1.11 §7.2 and §11.6.
        ifndef ARM_DELAY
ARM_DELAY equ 5506
        endif
        org 0x1000
STATUS  equ 0x8000
CASE    equ 0x8001
FRAME   equ 312*64

entry:
        di
        ld sp,0xBFF0
        ld bc,0x7F8E : out (c),c ; Mode 2, disable both ROMs.
        ld bc,0x7FC0 : out (c),c
        ld bc,0xF782 : out (c),c
        ld hl,crtc_normal
.reg:   ld a,(hl) : cp 0xFF : jr z,.next
        ld bc,0xBC00 : out (c),a : inc hl
        ld a,(hl) : inc hl : ld b,0xBD : out (c),a : jr .reg
.next:  call draw_bars
        xor a : ld (CASE),a

repeat:
        xor a : ld (STATUS),a
        ld a,(CASE)
        ld bc,0x7F10 : out (c),c
        or a : ld a,0x4C : jr nz,.border : ld a,0x52
.border: out (c),a
        call sync_vbl

        ; First IVM toggle on even raster of row 32 seeds an even frame.
        ; The next frame origin then advances to odd before the RFD.
        ld de,1160
        call wait_usec
        ld bc,0xBC08 : out (c),c
seed_on:
        ld bc,0xBD03 : out (c),c
seed_off:
        ld bc,0xBD00 : out (c),c

arm_delay:
        ld de,ARM_DELAY
        call wait_usec
        ld bc,0xBC05 : out (c),c
        ld bc,0xBE00
        ld hl,one
arm_r5:
        outi                    ; R5=1 on the last character of row 4 raster 0.
        ld bc,0xBD00
restore_r5:
        out (c),c               ; R5=0 on the following raster.

        ; Toggle again on even raster before the first possible VMA save.
        ld de,52
        call wait_usec
        ld bc,0xBC08 : out (c),c
        ld a,(CASE)
        or a : ld a,0 : jr z,.payload : ld a,3
.payload:
mid_on:
        ld bc,0xBD00 : out (c),a
mid_off:
        out (c),c

        ld de,700
        call wait_usec
        ld a,0xA5 : ld (STATUS),a
        ld a,(CASE) : xor 1 : ld (CASE),a
        jp repeat

; Row 0 has a single bar, row 1 has two. Count the extra rasters of
; the left bar to distinguish the first reload from the later save.
draw_bars:
        ld bc,0x7F00 : out (c),c : ld a,0x54 : out (c),a
        inc c : out (c),c : ld a,0x4B : out (c),a
        ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
        ld (hl),0 : ldir
        ld ix,0xC000 : ld b,8
.raster:
        ld (ix+16),0xFF : ld (ix+17),0xFF : ld (ix+18),0xFF : ld (ix+19),0xFF
        ld (ix+96),0xFF : ld (ix+97),0xFF : ld (ix+98),0xFF : ld (ix+99),0xFF
        ld (ix+112),0xFF : ld (ix+113),0xFF : ld (ix+114),0xFF : ld (ix+115),0xFF
        ld de,0x800 : add ix,de
        djnz .raster
        ret

one:    db 1
crtc_normal:
        db 0,63,1,40,2,46,3,0x8E,4,38,5,0,6,25,7,30,8,0,9,7,12,0x30,13,0,0xFF

; Phase drift calibrator shared with the C1 B6 probe. A 19,969 µs loop
; walks the IN through successive 19,968 µs frames.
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
