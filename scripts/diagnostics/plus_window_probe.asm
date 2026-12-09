; =============================================================================
; Plus Window-Edge Hardware Probe (2026-12-09)
; 4-page standalone CPC+ .CPR cartridge for a real 6128+ and RetroTINK capture.
; Assemble with plus_window_probe.py (uses sjasmplus), which generates
; plus_window.inc (page text, raster lines, CRTC tables, font).
;
; Every page: rows 0..9 (lines 0..79) are R1=40 text; the ISR sets R1=64 for
; the band region from line 80 and restores R1=40 at line 250. The ISR entry
; and delay up to the R1=64 write repeat plus-openitems-20261208 P1 cycle for
; cycle (photographed IMG_4435): the write lands after row 9's address latch
; (C0=40 of line 79; 7 us later on P1, whose HSYNC and PRI request start at
; C0=49), so the band region repeats row 10, bytes 800..927 of each bank.
; =============================================================================

ASIC_DCSR       equ 0x6C0F
ASIC_PRI        equ 0x6800
ASIC_SPLT       equ 0x6801
ASIC_SSA        equ 0x6802
ASIC_SSCR       equ 0x6804
ASIC_IVR        equ 0x6805
ASIC_BORDER     equ 0x6420

STACK           equ 0xBFF0
PAGE            equ 0xBF00
KEY_ARMED       equ 0xBF01
ISR_STATE       equ 0xBF02
LIVE_FRAME_CNT  equ 0xBF03
BAND_R3         equ 0xBF04      ; state 0: R3 for the band region
S1_PRI          equ 0xBF05      ; state 0: line of state 1
FRAME_R3        equ 0xBF06      ; state 1: R3 for the frame VSYNC at line 240
TOP_R7          equ 0xBF07      ; state 2: R7/R3 for the next frame's top
TOP_R3          equ 0xBF08
R1_DELAY        equ 8           ; plus-openitems ONSET_R1_DELAY (4 us per count)

                org 0x8000

; =============================================================================
; Cold cartridge entry (maps RAM, unlocks ASIC, copies to 0x8000, boots)
; =============================================================================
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

start:          ld bc,0x7F00
                ld a,0x8E : out (c),a           ; Mode 2, ROMs off
                ld a,0xB8 : out (c),a           ; RMR2: ASIC registers at 0x4000
                ld a,0x8E : out (c),a
                ld bc,0xF782 : out (c),c
                ld bc,0xF600 : out (c),c
                xor a : ld (KEY_ARMED),a
                ld a,START_PAGE : ld (PAGE),a
                jp run_page

; =============================================================================
; Helpers
; =============================================================================
common_init:    di
                im 1
                ld bc,0x7F00
                ld a,0x8E : out (c),a
                ld a,0x70 : ld (ASIC_DCSR),a
                xor a
                ld (ASIC_PRI),a
                ld (ASIC_SPLT),a
                ld (ASIC_SSA),a : ld (ASIC_SSA+1),a
                ld (ASIC_SSCR),a
                ld (ASIC_IVR),a
                ld hl,0x6004 : ld de,8 : ld b,16
.spr:           ld (hl),a : add hl,de : djnz .spr      ; sprites off (zero magnification)
                ld hl,pal_m2 : ld de,0x6400 : ld bc,4 : ldir
                ld hl,0 : ld (ASIC_BORDER),hl
                ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
                ld (hl),0 : ldir
                ret

crtc_table:     ld a,(hl) : cp 0xFF : ret z
                ld bc,0xBC00 : out (c),a : inc hl
                ld a,(hl) : inc hl
                ld b,0xBD : out (c),a
                jr crtc_table

print_block:    ld a,(hl) : cp 0xFF : ret z
                ld c,0 : rra : jr nc,.plain
                ld c,0xFF
.plain:         inc hl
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
.row:           ld a,(hl) : xor c : ld (de),a : inc hl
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

; Z set on a fresh key press (released since the last page change)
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

advance_page:   di
                xor a : ld (ASIC_PRI),a
                ld a,(PAGE) : inc a : cp PAGE_COUNT : jr c,.store
                xor a
.store:         ld (PAGE),a
                ; fall through

run_page:       di
                ld sp,STACK
                xor a : ld (ISR_STATE),a : ld (LIVE_FRAME_CNT),a
                call common_init
                ld a,(PAGE) : or a
                jp nz,page_onset

; =============================================================================
; PAGE 1/4: HSYNC blank edges. R2=49, R3=15 ends HSYNC on C0=0; R1=64 in the
; band region keeps display enable on through HSYNC. Raster r of every band
; row shows p1_lines line r.
; =============================================================================
page_edges:     ld hl,crtc_p1 : call crtc_table
                ld a,P1_R3 : ld (BAND_R3),a
                ld a,P1_S1_LINE : ld (S1_PRI),a
                ld a,0x8E : ld (FRAME_R3),a : ld (TOP_R3),a
                ld a,30 : ld (TOP_R7),a
                ld hl,p1_lines : ld de,128
                jr band_page

; =============================================================================
; PAGES 2..4/4: Full VBLANK onset. R7=14 + R3h=1 gives a 1-line VSYNC at C0=0
; of line 112 (no C-VSYNC); R7=30 / R3=0x8E restores the frame VSYNC at 240.
; Every raster shows the page's test line.
; =============================================================================
page_onset:     ld hl,crtc_p2 : call crtc_table
                ld a,0x1E : ld (BAND_R3),a : ld (TOP_R3),a
                ld a,120 : ld (S1_PRI),a
                ld a,0x8E : ld (FRAME_R3),a
                ld a,P2_ONSET_ROW : ld (TOP_R7),a
                ld a,(PAGE) : dec a
                ld hl,p2_lines : ld de,128
                or a : jr z,.got
.next:          add hl,de : dec a : jr nz,.next
.got:           ld de,0
                ; fall through

; HL = first raster line, DE = stride between raster lines (0: same line)
band_page:      ld ix,0xC000 + BAND_OFFSET
                ld b,8
.fill:          push bc
                push de
                push hl
                push ix : pop de
                ld bc,128 : ldir                ; line into bytes 800..927
                push ix : pop hl
                ld bc,2048 - BAND_OFFSET - 128 : ldir   ; self-replicate to 2047
                ld de,0x0800 : add ix,de        ; next raster bank
                pop hl
                pop de
                add hl,de
                pop bc
                djnz .fill

                ld a,(PAGE) : add a,a
                ld e,a : ld d,0
                ld hl,page_text_table : add hl,de
                ld a,(hl) : inc hl : ld h,(hl) : ld l,a
                call print_block

                ld a,0xC3 : ld (0x0038),a
                ld hl,isr_band : ld (0x0039),hl
                xor a : ld (ISR_STATE),a
                ld a,78 : ld (ASIC_PRI),a
                ld bc,0x7F00 : ld a,0x9E : out (c),a   ; mode 2, reset interrupt counter
                ei
.loop:          call check_next_key
                jr nz,.loop
                jp advance_page

; State 0 (line 78): R1=64 after C0=40 of line 79 (band region from line 80),
;   then the band R3. Entry to the R1 write is cycle-identical to
;   plus-openitems P1.
; State 1 (S1_PRI): R7=30 and the frame R3 for the VSYNC at line 240. PRI
;   is rewritten first: with HSYNC ending exactly on C0=0 (P1 band, R3=15)
;   the PRI line requests at C0=0 and again when HSYNC rises at C0=50.
; State 2 (line 250): R1=40, the top-of-frame R7/R3.
; Lines 78 and 250 run with R3=0x8E or 0x1E, so they request once.
isr_band:       push af : push bc : push hl
                ld a,(ISR_STATE)
                or a : jr z,.s0
                dec a : jr z,.s1
                ld bc,0xBC01 : out (c),c : ld bc,0xBD28 : out (c),c   ; R1=40
                ld bc,0xBC07 : out (c),c : ld a,(TOP_R7) : ld b,0xBD : out (c),a
                ld bc,0xBC03 : out (c),c : ld a,(TOP_R3) : ld b,0xBD : out (c),a
                ld a,78 : ld (ASIC_PRI),a
                xor a : ld (ISR_STATE),a
                ld hl,LIVE_FRAME_CNT : inc (hl)
                jr .out
.s0:            ld bc,0x7F8E : out (c),c                              ; mode 2 (timing as openitems)
                ld hl,0x0000 : ld (0x6400),hl                         ; pen 0 black
                ld a,R1_DELAY : dec a : jr nz,$-1
                ld bc,0xBC01 : out (c),c : ld bc,0xBD40 : out (c),c   ; R1=64
                ld bc,0xBC03 : out (c),c : ld a,(BAND_R3) : ld b,0xBD : out (c),a
                ld a,(S1_PRI) : ld (ASIC_PRI),a
                ld a,1 : ld (ISR_STATE),a
                jr .out
.s1:            ld a,250 : ld (ASIC_PRI),a
                ld bc,0xBC07 : out (c),c : ld bc,0xBD1E : out (c),c   ; R7=30
                ld bc,0xBC03 : out (c),c : ld a,(FRAME_R3) : ld b,0xBD : out (c),a
                ld a,2 : ld (ISR_STATE),a
.out:           pop hl : pop bc : pop af
                ei : ret

                include "plus_window.inc"

end_of_code:
                assert end_of_code <= 0xB000
