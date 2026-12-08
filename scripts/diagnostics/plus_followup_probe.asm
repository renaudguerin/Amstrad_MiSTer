; =============================================================================
; Plus Follow-up Hardware Probe Batch (2026-12-08)
; 3-page standalone CPC+ .CPR cartridge for real 6128+ + RetroTINK capture.
; Assemble with build_probe.py (uses sjasmplus).
; =============================================================================

ASIC_DCSR       equ 0x6C0F
ASIC_PPR0       equ 0x6C02
ASIC_PPR1       equ 0x6C06
ASIC_PRI        equ 0x6800
ASIC_SPLT       equ 0x6801
ASIC_SSA        equ 0x6802
ASIC_SSCR       equ 0x6804
ASIC_IVR        equ 0x6805
ASIC_BORDER     equ 0x6420

ISR_BASE        equ 0x3000
SLED_BASE       equ 0x3800
STACK           equ 0xBFF0

; Protocol & shared variables
PAGE            equ 0xBF00
PAGE_STATUS     equ 0xBF01      ; 0=measuring, 0x80=static done, 0x40=live running
CASE_INDEX      equ 0xBF02
REPETITION      equ 0xBF03
KEY_ARMED       equ 0xBF04
SYNC_DONE       equ 0xBF05
CASE_PTR        equ 0xBF08      ; dw
CUR_SCR         equ 0xBF14      ; dw
CUR_LIST        equ 0xBF16      ; dw
CUR_PPR         equ 0xBF18
CUR_RMODE       equ 0xBF19
CUR_T           equ 0xBF1A
LIVE_FRAME_CNT  equ 0xBF1C
TMP_VAL0        equ 0xBF20
TMP_VAL1        equ 0xBF21
TMP_VAL2        equ 0xBF22
B3_HIT_CNT      equ 0xBF24
B3_FIRST_T      equ 0xBF25
B3_FIRST_V      equ 0xBF26
REC_VAL0        equ 0xBF28
REC_VAL1        equ 0xBF29
REC_VAL2        equ 0xBF2A
REC_DF          equ 0xBF2B
REC_OR1         equ 0xBF2C
REC_OR2         equ 0xBF2D
REC_OR3         equ 0xBF2E
TOP_LMODE       equ 0xBF30
TOP_RMODE       equ 0xBF31
BOT_LMODE       equ 0xBF32
BOT_RMODE       equ 0xBF33
P3B_SCRATCH     equ 0xBF40
PPR_TARGET      equ 0xBF48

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

; =============================================================================
; RAM initialization
; =============================================================================
start:          ld bc,0x7F00
                ld a,0x8E : out (c),a
                ld a,0xB8 : out (c),a
                ld a,0x8E : out (c),a
                ld bc,0xF782 : out (c),c
                ld bc,0xF600 : out (c),c

                ld hl,handler_src : ld de,ISR_BASE : ld bc,handler_end - ISR_BASE
                ldir
                ld hl,dma_lists : ld de,0x1000 : ld bc,dma_lists_end - dma_lists
                ldir

                ; Build 63-NOP timing sled at SLED_BASE (0x3800..0x383E)
                ; followed by LD A,(ASIC_DCSR) and RET (3A 0F 6C C9)
                ld hl,SLED_BASE : ld de,SLED_BASE + 1 : ld bc,62
                ld (hl),0x00 : ldir
                ld hl,SLED_BASE + 63
                ld (hl),0x3A : inc hl
                ld (hl),ASIC_DCSR & 0xFF : inc hl
                ld (hl),ASIC_DCSR >> 8 : inc hl
                ld (hl),0xC9

                xor a : ld (KEY_ARMED),a
                ld a,START_PAGE : ld (PAGE),a
                jp run_page

; =============================================================================
; Common setup & display helpers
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
.spr:           ld (hl),a : add hl,de : djnz .spr
                ld hl,pal_m2 : ld de,0x6400 : ld bc,4 : ldir
                ld de,0x6420 : ld bc,2 : ldir
                ld hl,crtc_std : call crtc_table
                ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
                ld (hl),0 : ldir
                ret

crtc_table:     ld a,(hl) : cp 0xFF : ret z
                ld bc,0xBC00 : out (c),a : inc hl
                ld a,(hl) : inc hl
                ld b,0xBD : out (c),a
                jr crtc_table

crtc_set:       ld bc,0xBC00 : out (c),a
                ld b,0xBD : out (c),e
                ret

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

print_dec2:     ld b,0
.tens:          cp 10 : jr c,.units
                sub 10 : inc b : jr .tens
.units:         push af
                ld a,b : call print_nibble
                inc de
                pop af : call print_nibble
                inc de
                ret

clear_row23:    ld hl,0xC000 + 23*80
                ld b,8
.cr23:          push hl : push bc
                ld d,h : ld e,l : inc de
                ld (hl),0 : ld bc,79 : ldir
                pop bc : pop hl
                ld a,h : add a,8 : ld h,a
                djnz .cr23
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

wait_advance:   ld a,0x80 : ld (PAGE_STATUS),a
.loop:          call check_next_key
                jr nz,.loop
advance_page:   di
                ld a,(PAGE) : inc a : cp PAGE_COUNT : jr c,.store
                xor a
.store:         ld (PAGE),a
                jp run_page

set_im1:        ld a,0xC3 : ld (0x0038),a
                ld (0x0039),hl
                ret

wait_pri:       ld (ASIC_PRI),a
                ld hl,isr_flag : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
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

                ld a,(PAGE) : add a,a : ld e,a : ld d,0
                ld hl,page_text_table : add hl,de
                ld e,(hl) : inc hl : ld d,(hl) : ex de,hl
                call print_block

                ld a,(PAGE) : add a,a : ld e,a : ld d,0
                ld hl,page_handlers : add hl,de
                ld e,(hl) : inc hl : ld d,(hl) : ex de,hl
                jp (hl)

page_handlers:  dw page_1, page_2, page_3

; =============================================================================
; PAGE 1/3: Mixed-byte 0->2 (top) & 2->0 (bot)
; PAGE 2/3: Mixed-byte 2->1 (top) & 1->0 (bot)
; =============================================================================
page_1:         ld a,0x8C : ld (TOP_LMODE),a
                ld a,0x8E : ld (TOP_RMODE),a
                ld a,0x8E : ld (BOT_LMODE),a
                ld a,0x8C : ld (BOT_RMODE),a
                jr run_split_page

page_2:         ld a,0x8E : ld (TOP_LMODE),a
                ld a,0x8D : ld (TOP_RMODE),a
                ld a,0x8D : ld (BOT_LMODE),a
                ld a,0x8C : ld (BOT_RMODE),a

run_split_page: ld hl,pal_p9 : ld de,0x6400 : ld bc,32 : ldir
                ld hl,0x0000 : ld (ASIC_BORDER),hl

                ; Fill top 8 bands (56B/band starting at 0xC140)
                ld hl,band_bits
                ld de,0xC000 + 4*80
                ld b,8
.top_b:         push bc
                ld a,(hl) : inc hl : push hl
                call fill_band_56
                pop hl
                ex de,hl : ld bc,56 : add hl,bc : ex de,hl
                pop bc
                djnz .top_b

                ; Fill bottom 8 bands (56B/band starting at SPLIT_BOT_BASE)
                ld hl,band_bits
                ld de,SPLIT_BOT_BASE
                ld b,8
.bot_b:         push bc
                ld a,(hl) : inc hl : push hl
                call fill_band_56
                pop hl
                ex de,hl : ld bc,56 : add hl,bc : ex de,hl
                pop bc
                djnz .bot_b

                ld a,0x40 : ld (PAGE_STATUS),a
                ld a,30 : call wait_pri
.frame:         ld a,30 : ld (ASIC_PRI),a
                ld hl,isr_split_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call split_wait_a13

                ld b,0xF5
.vs_lo:         in a,(c) : rra : jr c,.vs_lo
.vs_hi:         in a,(c) : rra : jr nc,.vs_hi
.vs_end:        in a,(c) : rra : jr c,.vs_end
                ld hl,LIVE_FRAME_CNT : inc (hl)
                call check_next_key
                jp z,advance_page
                jp .frame

band_bits:      db 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01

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
; PAGE 3/3: DCSR Bit 3 (C8 vs C0) 64-us sweep & DMA0 ISR reproduction
; =============================================================================
page_3:         ld hl,running_text : call print_block

                ; Section A: Sweep CUR_T = 0..63
                xor a : ld (B3_HIT_CNT),a : ld (CUR_T),a
                ld a,0xFF : ld (B3_FIRST_T),a
.sweep_cell:    xor a : ld (TMP_VAL0),a         ; OR accumulator across reps
                xor a : ld (REPETITION),a
.sweep_rep:     ld a,0x70 : ld (ASIC_DCSR),a
                ld hl,0x1000 : ld (0x6C00),hl   ; List 0: PAUSE 0, INT|STOP
                xor a : ld (0x6C02),a           ; PPR0 = 0
                ld a,144 : ld (ASIC_PRI),a
                ld hl,isr_p3a_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                call p3_wait_a13                ; returns reading in TMP_VAL1

                ld a,(TMP_VAL1)
                ld hl,TMP_VAL0 : or (hl) : ld (hl),a
                bit 3,a : jr z,.no_hit
                ld a,(B3_FIRST_T) : cp 0xFF : jr nz,.inc_hit
                ld a,(CUR_T) : ld (B3_FIRST_T),a
                ld a,(TMP_VAL1) : ld (B3_FIRST_V),a
.inc_hit:       ld hl,B3_HIT_CNT : inc (hl)
.no_hit:        ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp SWEEP_REPS : jr nz,.sweep_rep

                ; Display OR result at grid cell (CUR_T)
                ld a,(CUR_T) : add a,a : ld e,a : ld d,0
                ld hl,p3a_addrs : add hl,de
                ld e,(hl) : inc hl : ld d,(hl)
                ld a,(TMP_VAL0) : call print_hex

                ld a,(CUR_T) : inc a : ld (CUR_T),a
                cp 64 : jr nz,.sweep_cell

                ; Print Section A summary on Row 12
                ld de,0xC000 + 12*80 + 23
                ld a,(B3_HIT_CNT) : call print_dec2
                ld a,(B3_FIRST_T) : cp 0xFF : jr z,.sec_b
                ld de,0xC000 + 12*80 + 35
                call print_hex
                ld de,0xC000 + 12*80 + 42
                ld a,(B3_FIRST_V) : call print_hex

                ; Section B: Exact B20PAUSE/B20PPR DI polling (6 cases x REPS trials)
.sec_b:         ld hl,p3b_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.b_case:        ld hl,(CASE_PTR)
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_LIST),de
                ld a,(hl) : ld (CUR_PPR),a : inc hl
                ld a,(hl) : ld (CUR_RMODE),a : inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_SCR),de
                ld (CASE_PTR),hl

                xor a : ld (REPETITION),a : ld (REC_DF),a
.b_rep:         call p3b_measure_a13            ; captures TMP_VAL0..2 under DI

                ld a,(REPETITION) : or a : jr nz,.b_cmp
                ld hl,TMP_VAL0 : ld de,REC_VAL0 : ld bc,3 : ldir
                ld hl,TMP_VAL0 : ld de,REC_OR1 : ld bc,3 : ldir
                jr .b_next
.b_cmp:         ld a,(TMP_VAL0) : ld hl,REC_OR1 : or (hl) : ld (hl),a
                ld a,(TMP_VAL1) : ld hl,REC_OR2 : or (hl) : ld (hl),a
                ld a,(TMP_VAL2) : ld hl,REC_OR3 : or (hl) : ld (hl),a
                ld hl,TMP_VAL0 : ld de,REC_VAL0 : ld b,3
.b_cl:          ld a,(de) : cp (hl) : jr nz,.b_diff
                inc hl : inc de : djnz .b_cl
                jr .b_next
.b_diff:        ld hl,REC_DF : inc (hl)
.b_next:        ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp REPS : jr nz,.b_rep

                ld de,(CUR_SCR)
                ld a,(REC_OR1) : call print_hex : inc de
                ld a,(REC_OR2) : call print_hex : inc de
                ld a,(REC_OR3) : call print_hex : inc de : inc de
                ld a,(REC_DF) : call print_hex

                ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
                cp P3B_COUNT : jp nz,.b_case

                xor a : ld (ASIC_PRI),a : ld (ASIC_IVR),a
                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

; =============================================================================
; Generated data tables
; =============================================================================
                include "plus_followup.inc"

; =============================================================================
; A13=1 handlers copied to 0x3000..0x33FF
; =============================================================================
handler_src:
                disp ISR_BASE

wait_flag_a13:  ei : halt : di : ret
isr_flag:       push af
                xor a : ld (ASIC_PRI),a
                inc a : ld (SYNC_DONE),a
                pop af
                ei : ret

wait_b_lines:   ld e,14
.wi:            dec e : jr nz,.wi
                nop : nop : nop
                djnz wait_b_lines
                ret

; -----------------------------------------------------------------------------
; RetroTINK-friendly split kernel (R3=0x82 @ C0=20, R3=0x8E @ C0=46)
; -----------------------------------------------------------------------------
split_wait_a13: ei : halt : di : ret
; Executes 2 setup scanlines (L32..L33) + E'=62 loop scanlines = 64 scanlines exact.
; Pre-called with PRI=30 arriving on L30 t~55 -> enters Mid row 12 at L96 -> Bot at L104 -> Tail at L168.
isr_split_entry:
                xor a : ld (ASIC_PRI),a
                ld bc,0x7F00 : ld a,(TOP_LMODE) : out (c),a ; arm LMODE before L31 t=53 HSYNC
                ld a,(TOP_RMODE) : ld c,a
                ld a,(TOP_LMODE) : ld d,a
                ld e,63 : ld b,0x7F : exx
                ld b,0xBC : ld c,3 : ld d,2 : ld e,20 : ld h,0x82 : ld l,14
                ld a,1 : dec a : jr nz,$-1      ; wait cleanly past L31 C0=40 row_latch
                call split_64_prep_and_run

                ; Mid row 12 (8 lines in normal Mode 2):
                call restore_std_crtc_a13
                ld b,5 : call wait_b_lines      ; reach L102 t ~ 6 -> align L103 t=44 (-8us vs B=6+nop*3)
                ld bc,0x7F00 : ld a,(BOT_LMODE) : out (c),a
                ld a,(BOT_RMODE) : ld c,a
                ld a,(BOT_LMODE) : ld d,a
                ld e,63 : ld b,0x7F : exx
                ld b,0xBC : ld c,3 : ld d,2 : ld e,20 : ld h,0x82 : ld l,14
                ld a,14 : dec a : jr nz,$-1     ; 57us (+2 nops = 59us -> -64+56 = -8us -> L103 t=44!)
                nop : nop
                call split_64_prep_and_run

                ; Restore standard CRTC & Mode 2 for tail + VSYNC:
                call restore_std_crtc_a13
                di : ret

; Called at L96/L168 t~1 with B=0xBD and R2 selected. Restores R2=46 (<14) and
; R0=63 (<31) first so no spurious t=14 HSYNC or C0=255 wrap occurs.
restore_std_crtc_a13:
                ld a,46 : out (c),a             ; t~1..7   R2=46 (< t=14!)
                dec b : xor a : out (c),a : inc b : ld a,63 : out (c),a ; R0=63 (<31!)
                dec b : ld a,1 : out (c),a : inc b : ld a,40 : out (c),a ; R1=40 (<40!)
                ld b,0x7F : ld a,0x8E : out (c),a ; GA=Mode 2 (< t=53!)
                ld bc,0xBC09 : out (c),c : inc b : ld a,7 : out (c),a ; R9=7
                ret

; Pre-called at L31/L103 t~41 with B=0xBC, C=3, D=2, E=20, H=0x82, L=14, C'=RMODE, D'=LMODE, E'=63.
; Sets R1=28, runs L32 setup line (R0=31, R9=15, R2=14, HSYNC_O @ 49..52), then 63 loop lines.
split_64_prep_and_run:
                ld a,1 : out (c),a : inc b : ld a,28 : out (c),a ; R1=28 (after C0=40)
                xor a : dec b : out (c),a : inc b               ; sel R0 (reaches L32 t~2!)
                ; --- L32 (t=2..62): R0=31, R9=15, R2=14 (HSYNC_O @ 49..52) ---
                ld a,31 : out (c),a                             ; t=2..8   R0=31 (<<31!)
                dec b : ld a,9 : out (c),a : inc b : ld a,15 : out (c),a ; t=8..22  R9=15
                dec b : out (c),d : inc b : out (c),l           ; t=22..32 R2=14 (<<46!)
                ld a,6 : dec a : jr nz,$-1                      ; t=32..57 (+25us)
                ld a,0x8E                                       ; t=57..59 (A=0x8E for loop)
                nop : nop : nop : nop                           ; t=59..63 (= -1 of L33 -> exit L96 t~2!)
                ; Note: B=0xBD, R2 already selected! E'=63 lines of exact 64.000us split:
.sl_loop:       out (c),e                       ; 4us  R2 = 20
                dec b                           ; 1us
                out (c),c                       ; 4us  sel R3
                inc b                           ; 1us
                out (c),h                       ; 4us  R3 = 0x82
                exx                             ; 1us
                out (c),c                       ; 4us  GA = mode_right
                nop : nop : nop : nop : nop     ; 5us
                exx                             ; 1us
                dec b                           ; 1us
                out (c),d                       ; 4us  sel R2
                inc b                           ; 1us  -> Sub-line 1 = 31us (+ next R2=14 by 35us!)
                out (c),l                       ; 4us  R2 = 14 (11us before t=46!)
                dec b                           ; 1us
                out (c),c                       ; 4us  sel R3
                inc b                           ; 1us
                out (c),a                       ; 4us  R3 = 0x8E (before C3=2!)
                exx                             ; 1us
                out (c),d                       ; 4us  GA = mode_left
                exx                             ; 1us
                dec b                           ; 1us
                out (c),d                       ; 4us  sel R2
                inc b                           ; 1us
                exx                             ; 1us
                dec e                           ; 1us
                exx                             ; 1us
                nop                             ; 1us
                jp nz,.sl_loop                  ; 3us  -> total = 64us exact!
                ret

; -----------------------------------------------------------------------------
; P3 Section A: 1-us sweep across STOP scanline using 0x3800 NOP sled
; -----------------------------------------------------------------------------
p3_wait_a13:    ei : halt : di : ret
isr_p3a_entry:  xor a : ld (ASIC_PRI),a
                ld b,3 : djnz $                 ; L145 t ~ 8us (before C53)
                ld a,0x01 : ld (ASIC_DCSR),a    ; enable DMA0 (PAUSE 0 on L145, INT|STOP on L146)
                ld b,1 : call wait_b_lines      ; L146 t ~ 14us (before STOP HSYNC @ t=46)
                ld a,(CUR_T) : ld c,a
                ld a,63 : sub c : ld l,a : ld h,SLED_BASE >> 8
                call .jump_hl                   ; reads (ASIC_DCSR) into A at T us!
                ld (TMP_VAL1),a
                ld a,0x70 : ld (ASIC_DCSR),a
                di : ret
.jump_hl:       jp (hl)

; -----------------------------------------------------------------------------
; P3 Section B: Exact B20PAUSE / B20PPR DI polling (A13=1 RAM, 0x3000+)
; -----------------------------------------------------------------------------
p3b_measure_a13:
                di
                xor a : ld (TMP_VAL0),a : ld (TMP_VAL1),a : ld (TMP_VAL2),a
                ld a,0x70 : ld (ASIC_DCSR),a
                ld a,200 : ld (ASIC_PRI),a
                ld a,0xA1 : ld (ASIC_IVR),a
                ld hl,(CUR_LIST) : ld (0x6C00),hl
                ld ix,P3B_SCRATCH
                ld a,(CUR_RMODE)
                cp 3 : jp z,.mode_ppr
                xor a : ld (ASIC_PPR0),a
                ld a,(CUR_RMODE)
                cp 1 : jp z,.mode_plus2
                cp 2 : jp z,.mode_ix

; mode 0: exact pause.asm (00 PAUSE 0 & 00 NOP)
.mode_exact:    call sync_vsync_a13
                jr nc,.m0_sync : jp .vs_timeout
.m0_sync:       ld b,8
.m0_delay:      djnz .m0_delay
                ld a,(ASIC_DCSR) : ld (ix+1),a
                bit 0,a : jr z,.m0_idle : jp .err_active
.m0_idle:       ld de,0
                ld a,1 : ld (ASIC_DCSR),a
                ld a,(ASIC_DCSR) : ld (ix+2),a
.m0_poll:       ld a,(ASIC_DCSR)
                bit 0,a : jr z,.stopped
                inc de
                bit 2,d : jr z,.m0_poll
                jr .poll_timeout

; mode 1: exact pause.asm with +2us inserted before .poll
.mode_plus2:    call sync_vsync_a13
                jr nc,.m1_sync : jp .vs_timeout
.m1_sync:       ld b,8
.m1_delay:      djnz .m1_delay
                ld a,(ASIC_DCSR) : ld (ix+1),a
                bit 0,a : jr z,.m1_idle : jp .err_active
.m1_idle:       ld de,0
                ld a,1 : ld (ASIC_DCSR),a
                ld a,(ASIC_DCSR) : ld (ix+2),a
                nop : nop
.m1_poll:       ld a,(ASIC_DCSR)
                bit 0,a : jr z,.stopped
                inc de
                bit 2,d : jr z,.m1_poll
                jr .poll_timeout

.stopped:       ld (TMP_VAL0),a
                ld a,(ASIC_DCSR) : ld (TMP_VAL1),a
                ld a,0x70 : ld (ASIC_DCSR),a
                ld a,(ASIC_DCSR) : ld (TMP_VAL2),a
                ret

.err_active:
.poll_timeout:
.vs_timeout:    ld (TMP_VAL0),a
                ld a,0xEE : ld (TMP_VAL1),a
                ld a,0x70 : ld (ASIC_DCSR),a
                ld a,(ASIC_DCSR) : ld (TMP_VAL2),a
                ret

; mode 2: exact pause.asm polling with LD A,(IX+0) (opcode trailing byte 0x00)
.mode_ix:       ld iy,P3B_SCRATCH
                ld ix,ASIC_DCSR
                call sync_vsync_a13
                jr nc,.m2_sync : jp .vs_timeout
.m2_sync:       ld b,8
.m2_delay:      djnz .m2_delay
                ld a,(ASIC_DCSR) : ld (iy+1),a
                bit 0,a : jr z,.m2_idle : jp .err_active
.m2_idle:       ld de,0
                ld a,1 : ld (ASIC_DCSR),a
                ld a,(ASIC_DCSR) : ld (iy+2),a
.m2_poll:       ld a,(ix+0)
                bit 0,a : jr z,.stopped
                inc de
                bit 2,d : jr z,.m2_poll
                jr .poll_timeout

; mode 3: exact ppr.asm (PPR0=0F & PPR0=07)
.mode_ppr:      ld hl,ASIC_PPR0 : ld (PPR_TARGET),hl
                ld a,(CUR_PPR) : ld (PPR_TARGET+2),a
                ld iy,PPR_TARGET
                ld a,7 : ld (ASIC_PPR0),a : ld (ASIC_PPR1),a
                call sync_vsync_a13
                jr nc,.m3_sync : jp .vs_timeout
.m3_sync:       ld a,1 : ld (ASIC_DCSR),a
                ld b,54
.m3_delay:      djnz .m3_delay
                ld a,(ASIC_DCSR) : ld (ix+1),a
                bit 0,a : jr nz,.m3_act : jp .err_active
.m3_act:        ld l,(iy+0) : ld h,(iy+1) : ld a,(iy+2)
                ld (hl),a
                ld a,(ASIC_DCSR) : ld (ix+2),a
                ld de,0
.m3_poll:       ld a,(ASIC_DCSR)
                bit 0,a : jr z,.stopped3
                inc de
                bit 4,d : jr z,.m3_poll
                jr .poll_to3
.stopped3:      jp .stopped
.poll_to3:      jp .poll_timeout

sync_vsync_a13: ld bc,0xF500 : ld de,0x1000
.off:           in a,(c) : rra : jr nc,.low
                dec de : ld a,d : or e : jr nz,.off
                scf : ret
.low:           ld de,0x1000
.on:            in a,(c) : rra : jr c,.high
                dec de : ld a,d : or e : jr nz,.on
                scf : ret
.high:          or a : ret

handler_end:
                assert (handler_end - ISR_BASE) <= 0x700
                ent
