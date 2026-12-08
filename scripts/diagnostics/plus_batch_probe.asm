; Unified 9-page CPC 6128 Plus hardware probe batch (2026-12-07).
; Single-session CRT photography cartridge (no oscilloscope required).
;
; Memory map (after cold boot copy 0000-3FFF -> 8000-BFFF, both ROMs off):
;   0x0038       : IM1 jump overlay (used for PRI / 52-line sync anchors)
;   0x1000-10FF  : DMA lists (16 bytes each)
;   0x3000-33FF  : A13=1 interruptible timing loops & ISRs (copied from handler_src)
;   0x3F40-3F42  : Cold-POR DCSR samples (COLD0 pre-52, COLD1 post-PRI, COLD2 post-52)
;   0x4000-7FFF  : ASIC register page (RMR2 = 0xB8)
;   0x8000-AFFF  : Code, font, page tables (<= 0x3000 bytes)
;   0xBF00-BFFF  : Protocol variables & stack (0xBFF0)
;   0xC000-FFFF  : Screen RAM

ASIC_PRI        equ 0x6800
ASIC_SPLT       equ 0x6801
ASIC_SSA        equ 0x6802
ASIC_SSCR       equ 0x6804
ASIC_IVR        equ 0x6805
ASIC_DCSR       equ 0x6C0F
ASIC_BORDER     equ 0x6420

ISR_BASE        equ 0x3000
COLD_DCSR       equ 0x3F40      ; +0=COLD0, +1=COLD1, +2=COLD2
STACK           equ 0xBFF0

; Protocol bytes (matches plus_hw_probes_sim convention)
PAGE            equ 0xBF00
PAGE_STATUS     equ 0xBF01      ; 0=measuring, 0x80=static done, 0x40=live display running
CASE_INDEX      equ 0xBF02
REPETITION      equ 0xBF03
KEY_ARMED       equ 0xBF04
SYNC_DONE       equ 0xBF05
IRQ_TICKS       equ 0xBF06      ; dw: 8us tick count captured by ISR
CASE_PTR        equ 0xBF08      ; dw
REC_VAL0        equ 0xBF0A      ; db/dw: first repetition reference
REC_VAL1        equ 0xBF0B
REC_VAL2        equ 0xBF0C
REC_VAL3        equ 0xBF0D
REC_DF          equ 0xBF0E      ; db: mismatch count across REPS
CUR_R2          equ 0xBF10
CUR_R3          equ 0xBF11
CUR_GAP         equ 0xBF12
CUR_SCR         equ 0xBF14      ; dw
CUR_LIST        equ 0xBF16      ; dw
CUR_PPR         equ 0xBF18
CUR_RMODE       equ 0xBF19
CUR_VFILL       equ 0xBF1A
LIVE_FRAME_CNT  equ 0xBF1C      ; db: frame counter for live pages (P1/P5/P6/P9)
P1_C4           equ 0xBF1E      ; db: tracking C4 during Page 1 bursts
TMP_VAL0        equ 0xBF20
TMP_VAL1        equ 0xBF21
TMP_VAL2        equ 0xBF22
TMP_VAL3        equ 0xBF23

                org 0x8000

; =============================================================================
; Cold boot: runs from cartridge ROM at 0x0000 (position-independent until jp start).
; Captures COLD0 (<1 line), COLD1 (post-PRI, <20 lines), COLD2 (post-52 lines)
; BEFORE LDIR (which itself takes ~1536 scanlines).
; =============================================================================
boot:           di
                ld sp,STACK
                ld bc,0x7F00
                ld a,0xC0 : out (c),a       ; base RAM config
                ld a,0x8A : out (c),a       ; Mode 2, lower ROM on, upper off

                ; Unlock ASIC right from ROM (offset -0x8000)
                ld bc,0xBC00
                ld hl,unlock_seq - 0x8000
                ld e,17
.bunl:          ld a,(hl) : out (c),a : inc hl
                dec e : jr nz,.bunl
                ld bc,0x7F00
                ld a,0xB8 : out (c),a       ; map ASIC page at 4000-7FFF

                ; COLD0: read DCSR immediately (~50us after reset, before any HSYNC/52L)
                ld a,(ASIC_DCSR)
                ld (COLD_DCSR+0),a

                ; Program standard CRTC so HSYNC & PRI actually run (DI throughout)
                ld hl,crtc_std - 0x8000
.bcrtc:         ld a,(hl) : cp 0xFF : jr z,.bcrtc_done
                ld bc,0xBC00 : out (c),a : inc hl
                ld a,(hl) : inc hl
                ld b,0xBD : out (c),a
                jr .bcrtc
.bcrtc_done:
                ; COLD1: set PRI=4, wait ~12 scanlines (~768us, PRI fires, <52L, no ACK)
                ld a,4 : ld (ASIC_PRI),a
                ld b,12
.bw1:           ld e,15
.bw1i:          dec e : jr nz,.bw1i         ; 15*4 = 60us
                djnz .bw1                   ; ~768us (~12 lines)
                ld a,(ASIC_DCSR)
                ld (COLD_DCSR+1),a

                ; COLD2: disable PRI=0, wait ~64 scanlines (~4096us, 52L overflows, no ACK)
                xor a : ld (ASIC_PRI),a
                ld b,64
.bw2:           ld e,15
.bw2i:          dec e : jr nz,.bw2i
                djnz .bw2
                ld a,(ASIC_DCSR)
                ld (COLD_DCSR+2),a

                ; Copy 16 KiB cartridge bank 0 to RAM 8000-BFFF and jump to RAM
                ld hl,0 : ld de,0x8000 : ld bc,0x4000
                ldir
                jp start

; =============================================================================
; RAM startup
; =============================================================================
start:          ld bc,0x7F00
                ld a,0x8E : out (c),a       ; Mode 2, both ROMs off
                ld a,0xB8 : out (c),a       ; ensure ASIC page mapped
                ld a,0x8E : out (c),a
                ld bc,0xF782 : out (c),c    ; PPI A out, B in, C out
                ld bc,0xF600 : out (c),c

                ; Copy A13=1 runtime handlers to 0x3000 and DMA lists to 0x1000
                ld hl,handler_src : ld de,ISR_BASE : ld bc,handler_end - ISR_BASE
                ldir
                ld hl,dma_lists : ld de,0x1000 : ld bc,dma_lists_end - dma_lists
                ldir

                xor a : ld (KEY_ARMED),a
                ld a,START_PAGE : ld (PAGE),a
                jp run_page

; =============================================================================
; Common hardware init & helpers
; =============================================================================
common_init:    di
                im 1
                ld bc,0x7F00
                ld a,0x8E : out (c),a       ; Mode 2, both ROMs off
                ld a,0x70 : ld (ASIC_DCSR),a
                xor a
                ld (ASIC_PRI),a
                ld (ASIC_SPLT),a
                ld (ASIC_SSA),a : ld (ASIC_SSA+1),a
                ld (ASIC_SSCR),a
                ld (ASIC_IVR),a             ; IVR=0 (auto-clear)
                ld hl,0x6004 : ld de,8 : ld b,16
.spr:           ld (hl),a : add hl,de : djnz .spr
                ; Palette: pen 0=black, pen 1=white, border=dark blue
                ld hl,pal_m2 : ld de,0x6400 : ld bc,4 : ldir
                ld de,0x6420 : ld bc,2 : ldir
                ld hl,crtc_std : call crtc_table
                ; Clear screen
                ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
                ld (hl),0 : ldir
                ret

crtc_table:     ld a,(hl) : cp 0xFF : ret z
                ld bc,0xBC00 : out (c),a : inc hl
                ld a,(hl) : inc hl
                ld b,0xBD : out (c),a
                jr crtc_table

; A = reg, E = val
crtc_set:       ld bc,0xBC00 : out (c),a
                ld b,0xBD : out (c),e
                ret

; Print page text block (HL -> flags, dw addr, zstr, ..., 0xFF)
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

; Print A as 2 hex digits at DE, advancing DE by 2
print_hex:      push af
                rrca : rrca : rrca : rrca
                and 0x0F : call print_nibble
                inc de
                pop af
                and 0x0F : call print_nibble
                inc de
                ret

print_nibble:   cp 10 : jr c,.dig
                add a,'A'-10 : jr .drw
.dig:           add a,'0'
.drw:           ld c,0 : jp glyph

; Print HL as 4 hex digits at DE, advancing DE by 4
print_hex16:    ld a,h : call print_hex
                ld a,l : jp print_hex

; Print A as 2 decimal digits (00..99) at DE, advancing DE by 2
print_dec2:     ld b,0
.tens:          cp 10 : jr c,.units
                sub 10 : inc b : jr .tens
.units:         push af
                ld a,b : call print_nibble
                inc de
                pop af : call print_nibble
                inc de
                ret

; Clear row 23 (progress / done line)
clear_row23:    ld hl,0xC000 + 23*80
                ld b,8
.cr23:          push hl
                push bc
                ld d,h : ld e,l : inc de
                ld (hl),0 : ld bc,79 : ldir
                pop bc
                pop hl
                ld a,h : add a,8 : ld h,a
                djnz .cr23
                ret

; Keyboard + joystick scan: returns A=0xFF if nothing pressed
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

; Release-before-press check: returns Z=1 if should advance page, Z=0 otherwise
check_next_key: call scan_any
                inc a : jr nz,.pressed
                ld a,1 : ld (KEY_ARMED),a
                or a                        ; Z=0 (not advancing)
                ret
.pressed:       ld a,(KEY_ARMED) : or a : jr z,.no_adv
                xor a : ld (KEY_ARMED),a
                cp a                        ; Z=1 (advance!)
                ret
.no_adv:        ld a,1 : or a               ; Z=0
                ret

; Blocking wait on static finished pages
wait_advance:   ld a,0x80 : ld (PAGE_STATUS),a
.loop:          call check_next_key
                jr nz,.loop
advance_page:   di
                ld a,(PAGE) : inc a : cp PAGE_COUNT : jr c,.store
                xor a
.store:         ld (PAGE),a
                jp run_page

; Install IM1 vector at 0x0038 -> JP HL
set_im1:        ld a,0xC3 : ld (0x0038),a
                ld (0x0039),hl
                ret

; Wait for one PRI at line A (uses im1_flag at A13=1)
wait_pri:       ld (ASIC_PRI),a
                ld hl,isr_flag : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a    ; clear classic intcnt
                xor a : ld (SYNC_DONE),a
                jp wait_flag_a13

; =============================================================================
; Page dispatcher
; =============================================================================
run_page:       di
                ld sp,STACK
                xor a : ld (PAGE_STATUS),a : ld (CASE_INDEX),a
                ld (REPETITION),a : ld (LIVE_FRAME_CNT),a
                call common_init

                ; Print page text block
                ld a,(PAGE) : add a,a : ld e,a : ld d,0
                ld hl,page_text_table : add hl,de
                ld e,(hl) : inc hl : ld d,(hl) : ex de,hl
                call print_block

                ; Dispatch to page handler
                ld a,(PAGE) : add a,a : ld e,a : ld d,0
                ld hl,page_handlers : add hl,de
                ld e,(hl) : inc hl : ld d,(hl) : ex de,hl
                jp (hl)

page_handlers:  dw page_1, page_2, page_3, page_4, page_5, page_6, page_7, page_8, page_9

; =============================================================================
; PAGE 1/9 (a): Magnified 02EF burst (8x) + 64us-gap 26th-HS release (8x)
;               + HSYNC-only reference bar (16 lines). Rock-steady 312 lines!
;
; Frame layout (312 scanlines total, R9=7 for text & tail):
;   Lines   0..55 (rows 0..6, C4=0..6)  : Title, legend, ruler + vertical ticks
;   Lines  56..71 (16 lines, 8x 2L)     : Top Band = exact 02EF 2us burst
;   Lines  72..79 (8 lines, R9=7, R1=0) : Dark-blue separator gap
;   Lines  80..95 (16 lines, 8x 2L)     : Bottom Band = 25x2us + 10us gap + 26th HS @ C0=22
;   Lines  96..111 (16 lines, 16x 1L)   : HSYNC-only reference bar @ C0=22 (R3l=1)
;   Lines 112..311 (200 lines = 25x8)   : Dark-blue border, frame VSYNC @ L240, wrap @ L312
; =============================================================================
page_1:         ld a,0x40 : ld (PAGE_STATUS),a
                ; Wait one normal frame so display settles
                ld a,54 : call wait_pri
.frame:         ; Anchor at PRI=54 (2 lines before line 56, inside ruler row 6, C4=6, C9=6)
                ld a,54 : ld (ASIC_PRI),a
                ld hl,isr_p1_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p1_wait_a13            ; executes entire L56..L111 band sequence with 0 jitter!

                ; Now at line 112 (C4=96): CRTC already set to R4=120, R7=112, R6=96, R9=7, R1=40
                ; Wait for normal frame VSYNC (line 240..248) via PPI B bit 0
                ld b,0xF5
.vs_lo:         in a,(c) : rra : jr c,.vs_lo
.vs_hi:         in a,(c) : rra : jr nc,.vs_hi
.vs_end:        in a,(c) : rra : jr c,.vs_end

                ; In VBLANK after line 248 (C4=113): restore R6=25 for next frame's rows 0..6
                ld a,6 : ld e,25 : call crtc_set
                ld hl,LIVE_FRAME_CNT : inc (hl)
                call check_next_key
                jp z,advance_page
                jp .frame

; =============================================================================
; PAGE 2/9 (b): pHx coincidence rule (R0=63, R2=50/51, R3l=11..15, R3h=8)
; =============================================================================
page_2:         ld hl,running_text : call print_block
                ld hl,p2_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.case:          ld hl,(CASE_PTR)
                ld a,(hl) : ld (CUR_R2),a : inc hl
                ld a,(hl) : ld (CUR_R3),a : inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl
                ld (CUR_SCR),de : ld (CASE_PTR),hl

                ; Keep standard CRTC (R2=46, R3=0x8E) during PRI=238 anchor so PRI phase
                ; never shifts with case R2/R3; isr_p2_entry writes CUR_R2/CUR_R3 on L239!
                ld hl,crtc_std : call crtc_table
                ld a,200 : call wait_pri

                xor a : ld (REPETITION),a : ld (REC_DF),a
.rep:           ld hl,crtc_std : call crtc_table
                ld a,200 : call wait_pri
                ; Anchor at PRI=238 (standard R2=46, R3=0x8E)
                ld a,238 : ld (ASIC_PRI),a
                ld hl,isr_p2_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p2_measure_a13         ; returns 16-bit tick count in IRQ_TICKS

                ; Compare against rep 0
                ld hl,(IRQ_TICKS)
                ld a,(REPETITION) : or a : jr nz,.cmp
                ld (REC_VAL0),hl
                jr .next_rep
.cmp:           ld de,(REC_VAL0)
                or a : sbc hl,de : jr z,.next_rep
                ld hl,REC_DF : inc (hl)
.next_rep:      ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp REPS : jr nz,.rep

                ; Restore standard CRTC before drawing result row
                ld hl,crtc_std : call crtc_table
                ld de,(CUR_SCR)
                ld hl,(REC_VAL0) : call print_hex16
                inc de : inc de
                ; LINES = ticks >> 3
                ld hl,(REC_VAL0)
                srl h : rr l : srl h : rr l : srl h : rr l
                ld a,l : call print_dec2
                inc de : inc de : inc de : inc de
                ld a,(REC_DF) : call print_hex

                ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
                cp P2_COUNT : jp nz,.case

                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

; =============================================================================
; PAGE 3/9 (c): Odd <26-line VSYNC retrigger (ODD7 / EVEN8 / PARK28 x R3l=14/13)
; =============================================================================
page_3:         ld hl,running_text : call print_block
                ld hl,p3_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.case:          ld hl,(CASE_PTR)
                ld a,(hl) : ld (CUR_R3),a : inc hl
                ld a,(hl) : ld (CUR_GAP),a : inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl
                ld (CUR_SCR),de : ld (CASE_PTR),hl

                xor a : ld (REPETITION),a : ld (REC_DF),a
.rep:           ; Start from clean standard CRTC & wait 1 full frame so V26 is parked
                ld hl,crtc_std : call crtc_table
                ld a,2 : ld e,50 : call crtc_set
                ld a,(CUR_R3) : ld e,a : ld a,3 : call crtc_set
                ld a,180 : call wait_pri
                ; Now anchor at PRI=200 (C4=25, C9=0)
                ld a,200 : ld (ASIC_PRI),a
                ld hl,isr_p3_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p3_measure_a13

                ld hl,(IRQ_TICKS)
                ld a,(REPETITION) : or a : jr nz,.cmp
                ld (REC_VAL0),hl
                jr .next_rep
.cmp:           ld de,(REC_VAL0)
                or a : sbc hl,de : jr z,.next_rep
                ld hl,REC_DF : inc (hl)
.next_rep:      ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp REPS : jr nz,.rep

                ld hl,crtc_std : call crtc_table
                ld de,(CUR_SCR)
                ld hl,(REC_VAL0) : call print_hex16
                inc de : inc de
                ; Approximate whole lines: (ticks + 4) >> 3
                ld hl,(REC_VAL0) : ld bc,4 : add hl,bc
                srl h : rr l : srl h : rr l : srl h : rr l
                ld a,l : call print_dec2
                inc de : inc de : inc de : inc de
                ld a,(REC_DF) : call print_hex

                ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
                cp P3_COUNT : jp nz,.case

                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

; =============================================================================
; PAGE 4/9 (d-1): Short R3h gating — R52 resync table (R3h=1,2,3,4,8)
; =============================================================================
page_4:         ld hl,running_text : call print_block
                ld hl,p4_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.case:          ld hl,(CASE_PTR)
                ld a,(hl) : ld (CUR_R2),a : inc hl
                ld a,(hl) : ld (CUR_R3),a : inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl
                ld (CUR_SCR),de : ld (CASE_PTR),hl

                ld a,(CUR_R2) : ld e,a : ld a,2 : call crtc_set
                ld a,(CUR_R3) : ld e,a : ld a,3 : call crtc_set
                ld a,150 : call wait_pri
                ld a,150 : call wait_pri

                xor a : ld (REPETITION),a : ld (REC_DF),a
.rep:           ; Anchor at PRI=196 (44 lines before VSYNC at L240)
                ld a,196 : ld (ASIC_PRI),a
                ld hl,isr_p4_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p4_measure_a13

                ld hl,(IRQ_TICKS)
                ld a,(REPETITION) : or a : jr nz,.cmp
                ld (REC_VAL0),hl
                jr .next_rep
.cmp:           ld de,(REC_VAL0)
                or a : sbc hl,de : jr z,.next_rep
                ld hl,REC_DF : inc (hl)
.next_rep:      ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp REPS : jr nz,.rep

                ld hl,crtc_std : call crtc_table
                ld de,(CUR_SCR)
                ld hl,(REC_VAL0) : call print_hex16
                inc de : inc de
                ld a,(REC_DF) : call print_hex

                ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
                cp P4_COUNT : jp nz,.case

                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

; =============================================================================
; PAGE 5/9 (d-2): Live CRT lock R3h=1, R2=40, R3l=13 (R3=0x1D)
; PAGE 6/9 (d-3): Live CRT lock R3h=2, R2=40, R3l=15 (R3=0x2F)
; =============================================================================
page_5:         ld a,2 : ld e,40 : call crtc_set
                ld a,3 : ld e,0x1D : call crtc_set
                jr live_static_wait

page_6:         ld a,2 : ld e,40 : call crtc_set
                ld a,3 : ld e,0x2F : call crtc_set

live_static_wait:
                ld a,0x40 : ld (PAGE_STATUS),a
.loop:          ; ~20ms delay without polling VSYNC (in case CRT rolls / short VSYNC)
                ld bc,3200
.dly:           dec bc : ld a,b : or c : jr nz,.dly
                ld hl,LIVE_FRAME_CNT : inc (hl)
                call check_next_key
                jp z,advance_page
                jr .loop

; =============================================================================
; PAGE 7/9 (e-1): B20-5 DCSR cold-POR bit 7 + bit 3 (C8) readback sweep
; =============================================================================
page_7:         ; Display COLD0, COLD1, COLD2 captured in boot:
                ld de,0xC000 + 4*80 + 10
                ld a,(COLD_DCSR+0) : call print_hex
                ld de,0xC000 + 4*80 + 34
                ld a,(COLD_DCSR+1) : call print_hex
                ld de,0xC000 + 4*80 + 58
                ld a,(COLD_DCSR+2) : call print_hex

                ld hl,running_text : call print_block
                ld hl,p7_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.case:          ld hl,(CASE_PTR)
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_LIST),de
                ld a,(hl) : ld (CUR_PPR),a : inc hl
                ld a,(hl) : ld (CUR_RMODE),a : inc hl
                ld a,(hl) : ld (CUR_VFILL),a : inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_SCR),de
                ld (CASE_PTR),hl

                ; Fill rows 18..19 (lines 144..159) with CUR_VFILL so video bus fetches it
                ld a,(CUR_VFILL) : call fill_rows_18_19

                xor a : ld (REPETITION),a : ld (REC_DF),a
.rep:           ld a,0x70 : ld (ASIC_DCSR),a
                ld hl,(CUR_LIST) : ld (0x6C00),hl
                ld a,(CUR_PPR) : ld (0x6C02),a
                ; Anchor at PRI=144 (inside row 18, video bus fetching CUR_VFILL!)
                ld a,144 : ld (ASIC_PRI),a
                ld hl,isr_p7_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p7_measure_a13         ; fills TMP_VAL0 (R1), TMP_VAL1 (R2), TMP_VAL2 (POST)

                ld a,(REPETITION) : or a : jr nz,.cmp
                ld hl,TMP_VAL0 : ld de,REC_VAL0 : ld bc,3 : ldir
                jr .next_rep
.cmp:           ld hl,TMP_VAL0 : ld de,REC_VAL0 : ld b,3
.cloop:         ld a,(de) : cp (hl) : jr nz,.diff
                inc hl : inc de : djnz .cloop
                jr .next_rep
.diff:          ld hl,REC_DF : inc (hl)
.next_rep:      ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp REPS : jr nz,.rep

                ld de,(CUR_SCR)
                ld a,(REC_VAL0) : call print_hex : inc de
                ld a,(REC_VAL1) : call print_hex : inc de
                ld a,(REC_VAL2) : call print_hex : inc de : inc de : inc de
                ld a,(REC_DF) : call print_hex

                ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
                cp P7_COUNT : jp nz,.case

                xor a : call fill_rows_18_19
                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

fill_rows_18_19:
                ld c,a
                ld hl,0xC000 + 18*80
                ld b,8
.f18:           push hl : push bc
                ld (hl),c : ld d,h : ld e,l : inc de
                ld bc,159 : ldir
                pop bc : pop hl
                ld a,h : add a,8 : ld h,a
                djnz .f18
                ret

; =============================================================================
; PAGE 8/9 (e-2): B20-7 DMA REPEAT N=0..4 & combined REPEAT|LOOP order
; =============================================================================
page_8:         ld hl,running_text : call print_block
                ld hl,p8_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.case:          ld hl,(CASE_PTR)
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_LIST),de
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_SCR),de
                ld (CASE_PTR),hl

                xor a : ld (REPETITION),a : ld (REC_DF),a
.rep:           ld a,0x70 : ld (ASIC_DCSR),a
                ld hl,(CUR_LIST) : ld (0x6C00),hl
                xor a : ld (0x6C02),a       ; PPR0 = 0
                ld a,8 : ld (ASIC_PRI),a
                ld hl,isr_p8_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p8_measure_a13         ; fills TMP_VAL0..1 (LN16) & TMP_VAL2 (DCSR)

                ld a,(REPETITION) : or a : jr nz,.cmp
                ld hl,TMP_VAL0 : ld de,REC_VAL0 : ld bc,3 : ldir
                jr .next_rep
.cmp:           ld hl,TMP_VAL0 : ld de,REC_VAL0 : ld b,3
.cloop:         ld a,(de) : cp (hl) : jr nz,.diff
                inc hl : inc de : djnz .cloop
                jr .next_rep
.diff:          ld hl,REC_DF : inc (hl)
.next_rep:      ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp REPS : jr nz,.rep

                ld de,(CUR_SCR)
                ld hl,(REC_VAL0) : call print_hex16
                inc de : inc de
                ld a,(REC_VAL2) : call print_hex
                inc de : inc de : inc de
                ld a,(REC_DF) : call print_hex

                ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
                cp P8_COUNT : jp nz,.case

                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

; =============================================================================
; PAGE 9/9 (e-3): Plus mixed-byte mode split (0->2 at C0=14, 2->0 at C0=28)
; 8 one-hot bit bands (80, 40, 20, 10, 08, 04, 02, 01), 16 scanlines each
; across rows 4..19 (lines 32..159), using in-line R3l=2 HSYNCs!
; =============================================================================
page_9:         ; Load P9 16-colour palette (pens 0..15)
                ld hl,pal_p9 : ld de,0x6400 : ld bc,32 : ldir
                ; Top half: 8 one-hot bands of 56 bytes each (R1=28 -> 56B/row) starting at 0xC000+4*80 (0xC140)
                ld hl,p9_bits
                ld de,0xC000 + 4*80
                ld b,8
.band_top:      push bc
                ld a,(hl) : inc hl : push hl
                call fill_band_56
                pop hl
                ex de,hl : ld bc,56 : add hl,bc : ex de,hl
                pop bc
                djnz .band_top
                ; Mid separator row (row 12, R1=40 -> 80 bytes at 0xC300): leave black (0x00)
                ; Bottom half: 8 one-hot bands of 56 bytes each starting at 0xC300 + 80 = 0xC350
                ld hl,p9_bits
                ld de,0xC000 + 4*80 + 8*56 + 80
                ld b,8
.band_bot:      push bc
                ld a,(hl) : inc hl : push hl
                call fill_band_56
                pop hl
                ex de,hl : ld bc,56 : add hl,bc : ex de,hl
                pop bc
                djnz .band_bot

                ld a,0x40 : ld (PAGE_STATUS),a
                ld a,30 : call wait_pri
.frame:         ; Anchor at PRI=30 (2 lines before row 4 / line 32)
                ld a,30 : ld (ASIC_PRI),a
                ld hl,isr_p9_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p9_wait_a13

                ; Wait for normal frame VSYNC (line 240)
                ld b,0xF5
.vs_lo:         in a,(c) : rra : jr c,.vs_lo
.vs_hi:         in a,(c) : rra : jr nc,.vs_hi
.vs_end:        in a,(c) : rra : jr c,.vs_end
                ld hl,LIVE_FRAME_CNT : inc (hl)
                call check_next_key
                jp z,advance_page
                jp .frame

p9_bits:        db 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01

; Fill 1 band (56 bytes x 8 rasters) starting at DE with A
fill_band_56:   push de
                ld c,a : ld b,8
.r:             push de : push bc
                ld h,d : ld l,e : inc de
                ld (hl),c : ld bc,55 : ldir
                pop bc : pop de
                ld a,d : add a,8 : ld d,a
                djnz .r
                pop de
                ret

; =============================================================================
; Generated tables, text blocks, DMA lists, palettes, font
; =============================================================================
                include "plus_batch.inc"

; =============================================================================
; A13=1 runtime handlers (copied to 0x3000..0x33FF so no A13=0 fetch contention)
; =============================================================================
handler_src:
                disp ISR_BASE

; --- Simple flag sync helper ---
wait_flag_a13:  ei : halt : di : ret
isr_flag:       push af
                xor a : ld (ASIC_PRI),a
                inc a : ld (SYNC_DONE),a
                pop af
                ei : ret

; --- Exact scanline delay: wait B scanlines (64us each, entry+exit ~10us) ---
; Inner loop: 15*4 - 1 + 1 + 4 = 64us per outer B step!
; Check: ld e,15 (2) + [14*(1+3) + (1+2)] (59) + djnz (4 when taken) = 65us!
; With ld e,14 (2) + [13*4 + 3] (55) + nop*3 (3) + djnz (4) = 64us exact!
wait_b_lines:   ld e,14                     ; 2 us
.wi:            dec e : jr nz,.wi           ; 13*4 + 3 = 55 us
                nop : nop : nop             ; 3 us
                djnz wait_b_lines           ; 4 us (taken) -> 64 us exact!
                ret

; --- Shared 8us-per-tick counter loop until IM1 IRQ fires ---
; Each tick = inc hl (2) + nop (1) + nop (1) + nop (1) + jp (3) = 8 us exact!
; 64 us (1 scanline) = EXACTLY 0x0008 ticks!
count_8us_loop: ld hl,0
                ei
.tick:          inc hl                      ; 2 us
                nop                         ; 1 us
                nop                         ; 1 us
                nop                         ; 1 us
                jp .tick                    ; 3 us -> 8 us / tick!

isr_capture_hl: ; Captures HL into IRQ_TICKS and unwinds count_8us_loop return address
                ld (IRQ_TICKS),hl
                pop hl                      ; discard interrupted PC inside count_8us_loop
                di
                ret

; --- P2 measurement (PRI=238 on std R2=46 -> program CUR_R2/CUR_R3 on L239 -> count 8us ticks) ---
p2_measure_a13: ei : halt : di : ret
isr_p2_entry:   xor a : ld (ASIC_PRI),a     ; disable PRI so only 52L IRQ fires
                ld bc,0x7F00 : ld a,0x9E : out (c),a    ; clear intcnt at L238
                ; Wait ~24us into line 239 (safely past L238 HSYNC, before L239 R2=50!)
                ld b,5 : djnz $
                ld bc,0xBC02 : out (c),c : ld b,0xBD : ld a,(CUR_R2) : out (c),a
                ld bc,0xBC03 : out (c),c : ld b,0xBD : ld a,(CUR_R3) : out (c),a
                ld hl,isr_capture_hl : ld (0x0039),hl
                call count_8us_loop
                di : ret

; --- P3 measurement (PRI=200, C4=25 -> R9=0 -> VS1@C4=28, VS2@C4=28+N -> count) ---
p3_measure_a13: ei : halt : di : ret
isr_p3_entry:   xor a : ld (ASIC_PRI),a
                ; At L200 (C4=25, C9=0): switch to R9=0, R4=120, R7=28 (VS1 in 3 lines!)
                ld bc,0xBC09 : out (c),c : ld b,0xBD : xor a : out (c),a
                ld bc,0xBC04 : out (c),c : ld b,0xBD : ld a,120 : out (c),a
                ld bc,0xBC07 : out (c),c : ld b,0xBD : ld a,28 : out (c),a

                ; Wait 8 lines (past VS1 end at C4=32, still before VS2 at C4=35+)
                ld b,6 : call wait_b_lines
                ; Program R7 = 28 + CUR_GAP (35, 36, or 56)
                ld bc,0xBC07 : out (c),c : ld b,0xBD
                ld a,(CUR_GAP) : add a,28 : out (c),a

                ; Wait until 1 line BEFORE VS2: we already elapsed ~6 lines since L200 (C4=25->31),
                ; VS2 is at C4 = 28 + GAP = 3 + GAP lines after L200.
                ; Remaining lines to (2 + GAP) = (2 + GAP) - 6 = GAP - 4 (for GAP=7 -> 3, 8 -> 4, 28 -> 24)
                ld a,(CUR_GAP) : sub 4 : ld b,a
                call wait_b_lines

                ; Now ~1 line before VS2: clear intcnt via MRER so resync won't fire early
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                ; Wait 1 exact line -> now ON the VS2 rise line (past C0=1 resync edge!)
                ld b,1 : call wait_b_lines

                ; Park R7=127 so no 3rd VSYNC occurs, then count 8us ticks to 52L IRQ
                ld bc,0xBC07 : out (c),c : ld b,0xBD : ld a,127 : out (c),a
                ld hl,isr_capture_hl : ld (0x0039),hl
                call count_8us_loop
                di : ret

; --- P4 measurement (PRI=196 -> MRER -> wait 43 lines -> count 8us ticks from L239) ---
p4_measure_a13: ei : halt : di : ret
isr_p4_entry:   xor a : ld (ASIC_PRI),a     ; no PRI before VSYNC!
                ld bc,0x7F00 : ld a,0x9E : out (c),a    ; intcnt = 0 at L196
                ld b,43 : call wait_b_lines ; advance 43 lines to L239 (intcnt=43 >= 32, < 52!)
                ld hl,isr_capture_hl : ld (0x0039),hl
                call count_8us_loop
                di : ret

; --- P7 measurement (PRI=144 inside row 18 -> enable DMA0 -> wait stop -> read DCSR) ---
p7_measure_a13: ei : halt : di : ret
isr_p7_entry:   xor a : ld (ASIC_PRI),a
                ld a,(CUR_RMODE) : cp 4 : jr z,.idle
                ld a,0x01 : ld (ASIC_DCSR),a    ; enable DMA0
                ; Wait enough lines for STOP: PPR0=0 -> 3 lines; PPR0=0F -> 18 lines
                ld a,(CUR_PPR) : or a : ld b,4 : jr z,.wdma
                ld b,18
.wdma:          call wait_b_lines
                jr .do_read
.idle:          ld b,4 : call wait_b_lines
.do_read:       ld a,(CUR_RMODE)
                or a : jr z,.m_abs
                cp 4 : jr z,.m_abs
                dec a : jr z,.m_hl
                dec a : jr z,.m_ix0
                ; mode 3: LD A,(IX+8) -> disp=08 (bit3=1)
                ld ix,ASIC_DCSR - 8
                ld a,(ix+8) : ld (TMP_VAL0),a
                ld a,(ix+8) : ld (TMP_VAL1),a
                jr .post
.m_ix0:         ld ix,ASIC_DCSR
                ld a,(ix+0) : ld (TMP_VAL0),a
                ld a,(ix+0) : ld (TMP_VAL1),a
                jr .post
.m_hl:          ld hl,ASIC_DCSR
                ld a,(hl) : ld (TMP_VAL0),a
                ld a,(hl) : ld (TMP_VAL1),a
                jr .post
.m_abs:         ld a,(ASIC_DCSR) : ld (TMP_VAL0),a
                ld a,(ASIC_DCSR) : ld (TMP_VAL1),a
.post:          ld a,0x70 : ld (ASIC_DCSR),a
                ld a,(ASIC_DCSR) : ld (TMP_VAL2),a
                di : ret

; --- P8 measurement (PRI=8 -> enable DMA0 -> poll DCSR once/line for 64 lines) ---
p8_measure_a13: ei : halt : di : ret
isr_p8_entry:   xor a : ld (ASIC_PRI),a
                ld a,0x01 : ld (ASIC_DCSR),a    ; enable DMA0 on line 8
                ; Wait 3 lines so line 10 (BASE stop) corresponds to LN = 0
                ld b,3 : call wait_b_lines
                ld hl,0                     ; LN counter
                ld c,64                     ; timeout = 64 lines
.poll:          ld a,(ASIC_DCSR)            ; 4 us
                ld b,a                      ; 1 us
                and 0x01                    ; 2 us (check ena0 == 0)
                jr z,.stopped               ; 2 us (not taken)
                inc hl                      ; 2 us
                ; Pad remainder of 64us scanline: 4+1+2+2+2 = 11us, need 53us
                ld e,11                     ; 2 us
.ppad:          dec e : jr nz,.ppad         ; 10*4 + 3 = 43 us
                nop : nop : nop : nop       ; 4 us
                dec c : jr nz,.poll         ; 1+3 = 4 us -> total 64 us exact!
                ld hl,0xFFFF
                ld a,(ASIC_DCSR) : ld b,a
.stopped:       ld (TMP_VAL0),hl
                ld a,b : ld (TMP_VAL2),a
                ld a,0x70 : ld (ASIC_DCSR),a
                di : ret

; --- P1 live bands (PRI=54 -> 4x 3L 02EF + 12L gap + 4x 3L 25x2us+26thHS + 20L HS-only) ---
; Exact 312.000 scanline frame!
;   Lines   0..55 (56L, C4=0..6, R9=7)     : Title, legend, ruler
;   Lines  56..67 (12L = 4x 3L)            : Top Band = exact 02EF 2us burst (90+56+46=192us)
;   Lines  68..79 (12L, R9=11)             : Dark-blue separator gap
;   Lines  80..91 (12L = 4x 3L)            : Bottom Band = 25x2us + 10us gap + 26th HS @ C0=22
;   Lines  92..111 (20L, R9=39 -> 1 row!)  : HSYNC-only reference bar @ C0=22 (R3l=1, 32+32us)
;   Lines 112..311 (200L = 25x8)           : Tail with frame VSYNC @ L240, wrap @ L312
p1_wait_a13:    ei : halt : di : ret
isr_p1_entry:   xor a : ld (ASIC_PRI),a
                ; Arrive at L54 right after HSYNC -> vc=6, rc=7 (R4=115, R7=107 already > 6!).
                exx : ld bc,0xBC00 : ld de,0x021C : ld hl,0x0386 : exx
                ld b,0xBC
                ld a,6 : out (c),a : inc b : ld a,127 : out (c),a : dec b       ; 14 us
                ld a,1 : out (c),a : inc b : xor a : out (c),a : dec b          ; 13 us
                ld hl,0x0000 : ld (ASIC_BORDER),hl                              ; 8 us
                ; Wait ~21us so vc=6,rc=7 wraps cleanly to vc=7,rc=0 before R9=0, and R0=1 lands at exact c0=0!
                ld e,5 : dec e : jr nz,$-1                                      ; 21 us -> vc=7, rc=0!
                ; On vc=7, rc=0: program R0=89, R9=0, R7=8 (VS_RISE on vc=7->8 @ c0=89->0!)
                xor a : out (c),a : inc b : ld a,89 : out (c),a : dec b         ; 13 us
                ld a,9 : out (c),a : inc b : xor a : out (c),a : dec b          ; 13 us (R9=0!)
                ld a,7 : out (c),a : inc b : ld a,8 : out (c),a : dec b         ; 14 us (R7=8!)
                ld a,8 : ex af,af'          ; A' holds next R7 target (8, 18, 28, 38)
                ld hl,ASIC_BORDER+1         ; G nibble byte: 00=black, 0F=bright green (0x6420=00)
                ld d,4                      ; 4x 3-scanline (192.000us exact!) 02EF bursts
.top_loop:      ; Pre-burst (42 us): R2=0, R3=0x01, GREEN, R0=1 @ t=0 (c0=89->0, VS_RISE fires!)
                ld a,2 : out (c),a : inc b : xor a : out (c),a : dec b          ; 13 us
                ld a,3 : out (c),a : inc b : ld a,0x01 : out (c),a : dec b      ; 14 us
                ld (hl),0x0F                                                    ; 3 us -> GREEN on @ C0_beam~20!
                xor a : out (c),a : inc b                                       ; 6 us (select R0, B=0xBD)
                ld a,1 : out (c),a                                              ; 6 us -> R0=1 @ t=0! (42us)
                ; --- Inside 56us burst (t=0..56): 7x2us w/ R9=0 (vc+=7), then 21x2us w/ R9=20 (vc+=1) = 28 lines! ---
                dec b                                                           ; 1 us
                ld a,9 : out (c),a : inc b : ld a,20 : out (c),a : dec b        ; 14 us (R9=20 -> 7+21=28 lines!)
                ld a,7 : out (c),a : inc b : ld a,127 : out (c),a : dec b       ; 14 us (R7=127)
                xor a : out (c),a : inc b : ld a,45                             ; 8 us (select R0, A=45)
                ld e,3 : dec e : jr nz,$-1                                      ; 13 us
                nop : nop                                                       ; 2 us
                out (c),a                                                       ; 4 us -> R0=45 @ t=56! (56us)
                ; --- Recovery line (t=56..102) + Next R0=89 line (t=102..150) = 94us exact! ---
                exx                                                             ; 1 us (B'=0xBC!)
                out (c),d : inc b : out (c),e : dec b                           ; 10 us (R2=28)
                out (c),h : inc b : out (c),l : dec b                           ; 10 us (R3=0x86)
                ld a,9 : out (c),a : inc b : xor a : out (c),a : dec b          ; 13 us (R9=0)
                exx : dec b                                                     ; 2 us (B=0xBC)
                nop : nop                                                       ; 2 us
                ex af,af' : add a,10 : ex af,af'                                ; 4 us (vc advances +10/burst!)
                ld (hl),0                                                       ; 3 us -> BLACK on line 3k+0!
                dec d : jr z,.top_done                                          ; 3 us (not taken)
                ld a,0 : out (c),a : inc b : ld a,89 : out (c),a : dec b        ; 14 us
                ld a,2 : out (c),a : inc b : ld a,46 : out (c),a : dec b        ; 14 us
                ld a,7 : out (c),a : inc b : ex af,af' : out (c),a : ex af,af' : dec b ; 14 us
                nop                                                             ; 1 us
                jp .top_loop                                                    ; 3 us -> 94us! (42+56+94=192us!)

.top_done:      ; 12-line dark-blue gap (R9=11, R0=63, R2=46, R3=0x86 -> 1 C4 row!)
                ; After 4 Top bursts (R7=8,18,28,38), vc is 48 -> gap wraps 48 -> 49!
                ld hl,0x0005 : ld (ASIC_BORDER),hl
                xor a : out (c),a : inc b : ld a,63 : out (c),a : dec b
                ld a,2 : out (c),a : inc b : ld a,46 : out (c),a : dec b
                ld a,9 : out (c),a : inc b : ld a,11 : out (c),a : dec b
                ld b,11 : call wait_b_lines
                ; On last line of gap -> wraps to vc=49, rc=0!
                ld b,0xBC
                ld hl,0x0000 : ld (ASIC_BORDER),hl
                exx : ld bc,0xBC00 : ld de,0x020C : ld hl,0x0214 : exx ; D'E'=(R2,12 -> C0=36!), H'L'=(R2,20)
                ld e,5 : dec e : jr nz,$-1
                xor a : out (c),a : inc b : ld a,83 : out (c),a : dec b         ; R0=83 (84us, locked c0=0!)
                ld a,3 : out (c),a : inc b : ld a,0x01 : out (c),a : dec b      ; R3=0x01
                ld a,9 : out (c),a : inc b : xor a : out (c),a : dec b          ; R9=0!
                ld a,7 : out (c),a : inc b : ld a,50 : out (c),a : dec b        ; R7=50 (VS_RISE on vc=49->50!)
                ; Delay 42us so first R0=1 lands at exact c0=83->0!
                ld e,10 : dec e : jr nz,$-1                                     ; 41 us
                nop                                                             ; +1 = 42us -> c0=83->0!

                ; --- BOTTOM BAND: 4x 3L (192.000us exact!) ---
                ; R0=83 (84us) + 24x2us (48us) + SubA R0=21,R2=12 (22us) + SubB R0=37,R2=20 (38us) = 192.000us!
                ld a,50 : ex af,af'         ; A' holds next R7 target (50, 60, 70, 80)
                ld hl,ASIC_BORDER+1
                ld d,4
.bot_loop:      ; Pre-burst (25 us): R2=0, R0=1 @ t=0 (c0=83->0, VS_RISE fires!)
                ld a,2 : out (c),a : inc b : xor a : out (c),a : dec b          ; 13 us (R2=0)
                xor a : out (c),a : inc b : ld a,1                              ; 8 us (sel R0, A=1)
                out (c),a                                                       ; 4 us -> R0=1 @ t=0! (25us)
                ; Inside 48us burst (48 us exact): 7x2us w/ R9=0, then 17x2us w/ R9=16 = 24 lines!
                ; Then C0=0 of Sub-line A (t=48) fires 25th HS (R2 still 0), and R2=12 fires TRUE 26th HS @ t=60 (12us gap!)
                dec b                                                           ; 1 us
                ld a,9 : out (c),a : inc b : ld a,16 : out (c),a : dec b        ; 14 us (R9=16 -> 7+17=24 lines!)
                ld a,7 : out (c),a : inc b : ld a,127 : out (c),a : dec b       ; 14 us (R7=127)
                ld (hl),0x0F                                                    ; 3 us -> GREEN on (masked by VBLANK!)
                xor a : out (c),a : inc b : ld a,21                             ; 8 us (sel R0, A=21 -> 22us SubA!)
                nop : nop : nop : nop                                           ; 4 us
                out (c),a                                                       ; 4 us -> R0=21 @ t=48! (48us)
                ; Post-burst (119 us exact -> 25+48+119 = 192.000 us!):
                exx                                                             ; 1 us (B'=0xBC!)
                out (c),d : inc b : out (c),e : dec b                           ; 10 us (R2=12 @ t=59 < 60!)
                nop : nop                                                       ; 2 us
                xor a : out (c),a : inc b : ld a,37 : out (c),a : dec b         ; 13 us (R0=37 @ t=74 -> 38us SubB!)
                out (c),h : inc b : out (c),l : dec b                           ; 10 us (R2=20 @ t=84 < 90!)
                ld a,9 : out (c),a : inc b : ld a,1 : out (c),a : dec b         ; 14 us (R9=1 @ t=98 < 108!)
                exx : dec b                                                     ; 2 us (B=0xBC)
                ex af,af' : add a,10 : ex af,af'                                ; 4 us (vc advances +10/burst!)
                ld (hl),0                                                       ; 3 us (BLACK on line 3k+0!)
                dec d : jr z,.bot_done                                          ; 3 us (not taken)
                xor a : out (c),a : inc b : ld a,83 : out (c),a : dec b         ; 13 us (R0=83!)
                ld a,9 : out (c),a : inc b : xor a : out (c),a : dec b          ; 13 us (R9=0 restored!)
                ld a,2 : out (c),a : inc b : ld a,46 : out (c),a : dec b        ; 14 us (R2=46!)
                ld a,7 : out (c),a : inc b : ex af,af' : out (c),a : ex af,af' : dec b ; 14 us (R7=next)
                jp .bot_loop                                                    ; 3 us -> 119us exact!

.bot_done:      ; --- HSYNC-ONLY REFERENCE BAR: 20 lines x 64.000us exact (32+32us, R0=31, R3=0x81, R9=7) ---
                ; Wait ~36us so Sub-line 1's R2=25 lands 1-char black HS bar @ C0_beam=27..28 (flush w/ Band 2!)
                ld e,9 : dec e : jr nz,$-1
                xor a : out (c),a : inc b : ld a,31 : out (c),a : dec b
                ld a,3 : out (c),a : inc b : ld a,0x81 : out (c),a : dec b
                ld a,9 : out (c),a : inc b : ld a,7 : out (c),a : dec b
                ld a,2 : out (c),a : inc b  ; leave B=0xBD, R2 selected permanently!
                ld hl,ASIC_BORDER+1
                xor a : ld (ASIC_BORDER),a
                ld (hl),0x0F                ; solid bright green across entire ref bar!
                ld d,20
.ref_loop:      ; Sub-line 1 (32 us exact): R2=25 -> 1-char black HS bar @ C0_beam=27..28 (flush w/ Band 2!)
                ld a,25 : out (c),a                                             ; 6 us
                ld e,6 : dec e : jr nz,$-1                                      ; 25 us
                nop                                                             ; 1 us -> 32 us!
                ; Sub-line 2 (32 us exact): R2=14 -> normal end-of-line HS @ 32+14=46 (off-screen!)
                ld a,14 : out (c),a                                             ; 6 us
                ld e,5 : dec e : jr nz,$-1                                      ; 21 us
                nop                                                             ; 1 us
                dec d : jr nz,.ref_loop                                         ; 4 us -> 32 us!

                ; --- Restore standard tail for lines 112..311 (EXACT 312-line / 768x273 frame!) ---
                ; vc=94: R6=94 (border), R7=94+16=110 (L240), R4=94+25-1=118 (L312), R9=7, R1=40
                ld b,0xBC
                ld hl,0x0008 : ld (ASIC_BORDER),hl
                xor a : out (c),a : inc b : ld a,63 : out (c),a : dec b
                ld a,1 : out (c),a : inc b : ld a,40 : out (c),a : dec b
                ld a,2 : out (c),a : inc b : ld a,46 : out (c),a : dec b
                ld a,3 : out (c),a : inc b : ld a,0x8E : out (c),a : dec b
                ld a,9 : out (c),a : inc b : ld a,7 : out (c),a : dec b
                ld a,6 : out (c),a : inc b : ld a,94 : out (c),a : dec b
                ld a,7 : out (c),a : inc b : ld a,110 : out (c),a : dec b
                ld a,4 : out (c),a : inc b : ld a,118 : out (c),a : dec b
                di : ret

; --- P9 live mixed-byte mode split (PRI=30, exact 32+32=64us loops!) ---
p9_wait_a13:    ei : halt : di : ret
isr_p9_entry:   xor a : ld (ASIC_PRI),a
                ; Arrive right after L30 HSYNC (start of L31). Queue Mode 0 (0x8C) BEFORE L31 HSYNC!
                ld bc,0x7F00 : ld a,0x8C : out (c),a
                ; Wait ~1 line to start of L32 (C0 ~ 2 of L32, now in Mode 0!)
                ld b,1 : call wait_b_lines
                ; Configure symmetric 32+32us split: R0=31, R1=28 (56B/row!), R3=0x82, R9=15 (8 real lines/row)
                ld b,0xBC
                ld a,0 : out (c),a : inc b : ld a,31 : out (c),a : dec b
                ld a,1 : out (c),a : inc b : ld a,28 : out (c),a : dec b
                ld a,3 : out (c),a : inc b : ld a,0x82 : out (c),a : dec b
                ld a,9 : out (c),a : inc b : ld a,15 : out (c),a : dec b
                ld a,2 : out (c),a : inc b  ; B=0xBD, R2 selected permanently!
                ld h,0x7F : ld l,0x8C : ld e,0x8E   ; Top: 0->2 (left=Mode0, right=Mode2!)
                ld d,64
.p9_top:        ; Sub-line 1 (32 us exact): R2=20, queue Mode 0 (L=0x8C) -> swapped to align with L32 phase
                ld a,20 : out (c),a                                             ; 6 us
                ld b,h : out (c),l : ld b,0xBD                                  ; 7 us
                ld a,4 : dec a : jr nz,$-1                                      ; 17 us (2+3*4+3=17)
                nop : nop                                                       ; 2 us -> 32 us!
                ; Sub-line 2 (32 us exact): R2=14 (HS @ 46), queue Mode 2 (E=0x8E)
                ld a,14 : out (c),a                                             ; 6 us
                ld b,h : out (c),e : ld b,0xBD                                  ; 7 us
                ld a,3 : dec a : jr nz,$-1                                      ; 13 us (2+2*4+3=13)
                nop : nop                                                       ; 2 us
                dec d : jr nz,.p9_top                                           ; 4 us -> 32 us!

                ; Mid row 12 (8 normal Mode 2 lines, R1=40)
                ld bc,0x7F00 : ld a,0x8E : out (c),a
                ld b,0xBC
                ld a,0 : out (c),a : inc b : ld a,63 : out (c),a : dec b
                ld a,1 : out (c),a : inc b : ld a,40 : out (c),a : dec b
                ld a,2 : out (c),a : inc b : ld a,46 : out (c),a : dec b
                ld a,3 : out (c),a : inc b : ld a,0x8E : out (c),a : dec b
                ld a,9 : out (c),a : inc b : ld a,7 : out (c),a : dec b
                ld b,7 : call wait_b_lines

                ; Bottom half (rows 13..20, 64 lines): Mode 2 -> Mode 0 at C0=20 (R1=28)
                ld b,0xBC
                ld a,0 : out (c),a : inc b : ld a,31 : out (c),a : dec b
                ld a,1 : out (c),a : inc b : ld a,28 : out (c),a : dec b
                ld a,3 : out (c),a : inc b : ld a,0x82 : out (c),a : dec b
                ld a,9 : out (c),a : inc b : ld a,15 : out (c),a : dec b
                ld a,2 : out (c),a : inc b
                ld h,0x7F : ld l,0x8C : ld e,0x8E   ; swap: L=Mode0, E=Mode2
                ld d,64
.p9_bot:        ; Sub-line 1 (32 us exact): R2=20, queue Mode 0 (L=0x8C)
                ld a,20 : out (c),a                                             ; 6 us
                ld b,h : out (c),l : ld b,0xBD                                  ; 7 us
                ld a,4 : dec a : jr nz,$-1                                      ; 17 us
                nop : nop                                                       ; 2 us -> 32 us!
                ; Sub-line 2 (32 us exact): R2=14 (HS @ 46), queue Mode 2 (E=0x8E)
                ld a,14 : out (c),a                                             ; 6 us
                ld b,h : out (c),e : ld b,0xBD                                  ; 7 us
                ld a,3 : dec a : jr nz,$-1                                      ; 13 us
                nop : nop                                                       ; 2 us
                dec d : jr nz,.p9_bot                                           ; 4 us -> 32 us!

                ; Restore Mode 2 + standard CRTC for rows 21..24 and VSYNC
                ld bc,0x7F00 : ld a,0x8E : out (c),a
                ld b,0xBC
                ld a,0 : out (c),a : inc b : ld a,63 : out (c),a : dec b
                ld a,1 : out (c),a : inc b : ld a,40 : out (c),a : dec b
                ld a,2 : out (c),a : inc b : ld a,46 : out (c),a : dec b
                ld a,3 : out (c),a : inc b : ld a,0x8E : out (c),a : dec b
                ld a,9 : out (c),a : inc b : ld a,7 : out (c),a : dec b
                di : ret

handler_end:
                ent
