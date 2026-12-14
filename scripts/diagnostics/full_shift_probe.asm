; =============================================================================
; Full SHIFT probe (2026-12-14): R3 width 6/5/4 displacement on a monitor.
; One source, two builds made by full_shift_probe.py (sjasmplus):
;   classic (-DCLASSIC=1): FSHIFT.BIN at &1000 in a DSK, RUN"FSHIFT
;   Plus    (-DCLASSIC=0): one-bank CPR, Plus sprite registration markers
; Technical information sourced from the "Amstrad CPC CRTC Compendium" by
; Longshot (CC BY-NC-ND 4.0), French v1.11 §14.3-14.4 pp.133-135.
;
; Mode 2, standard 64 us frame (R0=63 R2=46 R4=38 R7=30). The interrupt
; routine sets R3 at each of the six Gate Array interrupts, so every page
; keeps one C-VSYNC and one HSYNC per line. Page 1 sets the width per
; 52-line band; pages 2-4 hold one width for the whole frame.
; =============================================================================

STACK           equ 0xBFF0
PAGE            equ 0xBF00
KEY_ARMED       equ 0xBF01
INT_IDX         equ 0xBF02
R3_PTR          equ 0xBF03          ; word: R3 table of the current page

        IF CLASSIC
                org 0x1000
entry:          di
                ld sp,STACK
                ld bc,0x7FC0 : out (c),c        ; base 64K on 6128
                jr start
        ELSE
                org 0x8000
; Cold cartridge entry: map RAM, unlock the ASIC, copy the bank to &8000.
boot:           di
                ld sp,STACK
                ld bc,0x7F00
                ld a,0xC0 : out (c),a
                ld a,0x8A : out (c),a
                ld bc,0xBC00
                ld hl,unlock_seq - 0x8000
                ld e,17
.bunl:          ld a,(hl) : out (c),a : inc hl
                dec e : jr nz,.bunl
                ld hl,0 : ld de,0x8000 : ld bc,0x4000
                ldir
                jp start
        ENDIF

start:          im 1
                ld bc,0x7F8E : out (c),c        ; mode 2, both ROMs off
        IF !CLASSIC
                ld bc,0x7FB8 : out (c),c        ; RMR2: ASIC registers at &4000
                ld bc,0x7F8E : out (c),c
        ENDIF
                ld bc,0xF782 : out (c),c
                ld bc,0xF600 : out (c),c
                xor a : ld (KEY_ARMED),a
                ld a,START_PAGE : ld (PAGE),a
                jr run_page

advance_page:   di
                ld a,(PAGE) : inc a : cp PAGE_COUNT : jr c,.store
                xor a
.store:         ld (PAGE),a

run_page:       di
                ld sp,STACK
                ld hl,crtc_table : call set_crtc
                ld bc,0x7F00 : out (c),c : ld a,0x54 : out (c),a   ; pen 0 black
                inc c : out (c),c : ld a,0x4B : out (c),a          ; pen 1 white
                ld c,0x10 : out (c),c : ld a,0x54 : out (c),a      ; border black
        IF !CLASSIC
                call plus_init
        ENDIF
                ; Screen: row r of page p uses pattern row_maps[p][r].
                ld a,(PAGE)
                ld hl,row_maps
                or a : jr z,.map
                ld de,25
.next_map:      add hl,de : dec a : jr nz,.next_map
.map:           ld de,0xC000
                ld b,25
.row:           push bc
                push hl
                push de
                ld a,(hl)                  ; pattern index, 640 bytes each
                ld hl,patterns
                or a : jr z,.got
                ld bc,640
.pat:           add hl,bc : dec a : jr nz,.pat
.got:           ld b,8
.raster:        push bc
                push de
                ld bc,80 : ldir
                pop de
                ld a,d : add a,8 : ld d,a  ; next raster bank
                pop bc
                djnz .raster
                pop de
                ld hl,80 : add hl,de : ex de,hl
                pop hl
                inc hl
                pop bc
                djnz .row
                ; Text for this page.
                ld a,(PAGE) : add a,a : ld e,a : ld d,0
                ld hl,page_text_table : add hl,de
                ld a,(hl) : inc hl : ld h,(hl) : ld l,a
                call print_block
                ; R3 table for this page (six entries, one per interrupt).
                ld a,(PAGE) : ld l,a : ld h,0
                add hl,hl : ld e,l : ld d,h : add hl,hl : add hl,de   ; 6p
                ld de,r3_tables : add hl,de
                ld (R3_PTR),hl
                ld a,5 : ld (INT_IDX),a
                ld a,0xC3 : ld (0x0038),a
                ld hl,isr : ld (0x0039),hl
                ld bc,0x7F9E : out (c),c   ; mode 2, ROMs off, reset interrupt counter
                ei
.loop:          call check_next_key
                jr nz,.loop
                jp advance_page

; Interrupt k after the frame VSYNC (k=0 lands two lines into VSYNC, the
; others every 52 lines) writes entry k of the page's R3 table. The write
; falls early in the next line, before its HSYNC at C0=46.
isr:            push af : push bc : push hl
                ld b,0xF5 : in a,(c) : rra
                ld a,0 : jr c,.idx              ; VSYNC high: first interrupt
                ld a,(INT_IDX) : inc a
                cp 6 : jr c,.idx
                ld a,5
.idx:           ld (INT_IDX),a
                ld hl,(R3_PTR)
                add a,l : ld l,a : adc a,h : sub l : ld h,a
                ld a,(hl)
                ld bc,0xBC03 : out (c),c
                ld b,0xBD : out (c),a
                pop hl : pop bc : pop af
                ei
                ret

set_crtc:       ld a,(hl) : cp 0xFF : ret z
                ld bc,0xBC00 : out (c),a : inc hl
                ld a,(hl) : inc hl
                ld b,0xBD : out (c),a
                jr set_crtc

        IF !CLASSIC
ASIC_DCSR       equ 0x6C0F
ASIC_PRI        equ 0x6800
ASIC_SPLT       equ 0x6801
ASIC_SSA        equ 0x6802
ASIC_SSCR       equ 0x6804
ASIC_IVR        equ 0x6805
; ASIC defaults, one opaque 16x16 sprite (pen 1, red) per band, x1 zoom.
plus_init:      ld a,0x70 : ld (ASIC_DCSR),a
                xor a
                ld (ASIC_PRI),a
                ld (ASIC_SPLT),a
                ld (ASIC_SSA),a : ld (ASIC_SSA+1),a
                ld (ASIC_SSCR),a
                ld (ASIC_IVR),a
                ld hl,0x6004 : ld de,8 : ld b,16
.off:           ld (hl),a : add hl,de : djnz .off
                ld hl,0x4000 : ld de,0x4001 : ld bc,0x03FF
                ld (hl),1 : ldir           ; sprites 0-3: every pixel pen 1
                ld hl,0x00F0 : ld (0x6422),hl  ; sprite pen 1 red (RB, G)
                ld hl,sprite_attrs : ld de,0x6000 : ld b,4
.attr:          push bc
                ld bc,5 : ldir             ; X, Y, magnification
                ex de,hl : ld bc,3 : add hl,bc : ex de,hl
                pop bc
                djnz .attr
                ret
        ENDIF

; Text: db 0, dw address, string, 0 ... db 0xFF.
print_block:    ld a,(hl) : cp 0xFF : ret z
                inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl
.chr:           ld a,(hl) : inc hl
                or a : jr z,print_block
                push hl
                call glyph
                pop hl
                inc de
                jr .chr

glyph:          push de
                push hl
                sub 32 : ld l,a : ld h,0
                add hl,hl : add hl,hl : add hl,hl
                push bc
                ld bc,font : add hl,bc
                pop bc
                ld b,8
.row:           ld a,(hl) : ld (de),a : inc hl
                ld a,d : add a,8 : ld d,a
                djnz .row
                pop hl
                pop de
                ret

scan_any:       ld bc,0xF40E : out (c),c
                ld bc,0xF6C0 : out (c),c
                ld bc,0xF600 : out (c),c
                ld bc,0xF792 : out (c),c
                ld e,0xFF : ld d,0x40
.line:          ld b,0xF6 : out (c),d
                ld b,0xF4 : in a,(c)
                and e : ld e,a
                inc d : ld a,d : cp 0x4A : jr nz,.line
                ld bc,0xF782 : out (c),c
                ld bc,0xF600 : out (c),c
                ld a,e
                ret

; Z set on a fresh key press (released since the last page change).
check_next_key: call scan_any
                inc a : jr nz,.pressed
                ld a,1 : ld (KEY_ARMED),a
                or a
                ret
.pressed:       ld a,(KEY_ARMED) : or a : jr z,.no_adv
                xor a : ld (KEY_ARMED),a
                cp a
                ret
.no_adv:        ld a,1 : or a
                ret

                include "full_shift.inc"

end_of_code:
        IF CLASSIC
                assert end_of_code <= 0x8000
        ELSE
                assert end_of_code <= 0xB000
        ENDIF
