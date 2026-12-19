; =============================================================================
; Plus Open-Items Hardware Probe (2026-12-08)
; 6-page standalone CPC+ .CPR cartridge for real 6128+ + RetroTINK capture.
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
CUR_MASK        equ 0xBF34
CUR_WAIT        equ 0xBF35
CUR_SARREG      equ 0xBF36      ; dw
CUR_REDIR       equ 0xBF38      ; dw
B3_LAST_T       equ 0xBF3A
EV_T            equ 0xBF3B
EV_PRE          equ 0xBF3C
EV_POST         equ 0xBF3D
ONSET_STATE     equ 0xBF3E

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


print_hex16:    ld a,h : call print_hex
                ld a,l : jp print_hex

print_char:     push bc : ld c,0 : call glyph : pop bc
                inc de
                ret

print_dash2:    ld a,'-' : call print_char
                ld a,'-' : jp print_char

; A = value, prints hex or "--" if A == 0xFF
print_hex_ff:   cp 0xFF : jr z,print_dash2
                jp print_hex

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

page_handlers:  dw page_onset, page_mx1, page_mx2, page_mx3, page_b3, page_loop

; =============================================================================
; PAGE 1/6: Full VBLANK onset
; Lines 0..71 mode 2 text, 72..79 blank, 80..199 mode 1 band with R1=64.
; R7=14 + R3h=1 gives a 1-line VSYNC_I at C0=0 of line 112 (row 14): GA
; VBLANK starts there without C-VSYNC (R3h=1 never raises VSYNC_O, P4/P5).
; R7=30 / R3h=8 restores the real frame VSYNC at line 240.
; ISR chain: PRI 78 (mode 1, pen 0 grey, R1=64) -> PRI 120 (R7=30, R3=8E) ->
;            PRI 250 (R1=40, R7=14, R3=1E, mode 2, pen 0 black) -> PRI 78 ...
; =============================================================================
page_onset:     ld hl,pal_onset : ld de,0x6400 : ld bc,32 : ldir
                ld hl,ONSET_BORDER : ld (ASIC_BORDER),hl

                ; Fill bytes 800..2047 of each 2K raster bank with its 128-byte line
                ld hl,onset_lines
                ld de,0xC000 + 800
                ld b,8
.fill:          push bc
                push de
                ld bc,128 : ldir                ; HL advances to next RA pattern
                pop de
                push hl
                ld h,d : ld l,e
                push de
                ld bc,128 : ex de,hl : add hl,bc : ex de,hl
                ld bc,1248 - 128 : ldir         ; self-replicating copy
                pop de
                pop hl
                ld a,d : add a,8 : ld d,a       ; next RA bank
                pop bc
                djnz .fill

                ld bc,0xBC02 : out (c),c : ld bc,0xBD2A : out (c),c   ; R2=42 (C0=0 further from the left edge)
                ld bc,0xBC03 : out (c),c : ld bc,0xBD1E : out (c),c   ; R3=0x1E
                ld bc,0xBC07 : out (c),c : ld bc,0xBD0E : out (c),c   ; R7=14
                xor a : ld (ONSET_STATE),a
                ld hl,isr_onset : call set_im1
                ld a,78 : ld (ASIC_PRI),a
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                ld a,0x40 : ld (PAGE_STATUS),a
                ei
.loop:          call check_next_key
                jr nz,.loop
                di
                xor a : ld (ASIC_PRI),a
                jp advance_page

; =============================================================================
; PAGES 2..4/6: Mixed-byte split (follow-up kernel, unchanged)
; =============================================================================
page_mx1:       ld a,0x8C : ld (TOP_LMODE),a    ; 0 -> 1
                ld a,0x8D : ld (TOP_RMODE),a
                ld a,0x8D : ld (BOT_LMODE),a    ; 1 -> 2
                ld a,0x8E : ld (BOT_RMODE),a
                jr run_split_page

page_mx2:       ld a,0x8D : ld (TOP_LMODE),a    ; 1 -> 3
                ld a,0x8F : ld (TOP_RMODE),a
                ld a,0x8F : ld (BOT_LMODE),a    ; 3 -> 1
                ld a,0x8D : ld (BOT_RMODE),a
                jr run_split_page

page_mx3:
                ifdef EQUAL_RATE
                ld a,0x8C : ld (TOP_LMODE),a
                ld a,0x8F : ld (TOP_RMODE),a
                ld a,0x8F : ld (BOT_LMODE),a
                ld a,0x8C : ld (BOT_RMODE),a
                else
                ld a,0x8E : ld (TOP_LMODE),a    ; 2 -> 3
                ld a,0x8F : ld (TOP_RMODE),a
                ld a,0x8F : ld (BOT_LMODE),a    ; 3 -> 2
                ld a,0x8E : ld (BOT_RMODE),a

                endif
run_split_page: ld hl,pal_p9 : ld de,0x6400 : ld bc,32 : ldir
                ld hl,0x0000 : ld (ASIC_BORDER),hl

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

band_bits:
                ifdef EQUAL_RATE
                db 0x55,0xAA,0xF6,0x28,0xCE,0x33,0xCC,0xFF
                else
                db 0x80, 0x40, 0x20, 0x10, 0x08, 0x04, 0x02, 0x01
                endif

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
; PAGE 5/6: DCSR bit 3 trigger sweep
; Same ISR timing as follow-up P3/3 Section A (PRI=144, enable on L145 t~8,
; sled read stepped 1 us), with per-case channel mask and swept line offset.
; =============================================================================
page_b3:        ld hl,running_text : call print_block
                ld hl,p5_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.case:          ld hl,(CASE_PTR)
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_LIST),de
                ld a,(hl) : ld (CUR_MASK),a : inc hl
                ld a,(hl) : ld (CUR_WAIT),a : inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_SCR),de
                ld (CASE_PTR),hl

                xor a : ld (B3_HIT_CNT),a : ld (CUR_T),a
                ld (B3_FIRST_V),a : ld (EV_PRE),a : ld (EV_POST),a
                dec a : ld (B3_FIRST_T),a : ld (B3_LAST_T),a : ld (EV_T),a
.cell:          xor a : ld (REPETITION),a
.rep:           call b3_measure
                ld (TMP_VAL0),a
                bit 3,a : jr z,.no_hit
                ld hl,B3_HIT_CNT : inc (hl)
                ld a,(CUR_T) : ld (B3_LAST_T),a
                ld a,(B3_FIRST_T) : cp 0xFF : jr nz,.no_hit
                ld a,(CUR_T) : ld (B3_FIRST_T),a
                ld a,(TMP_VAL0) : ld (B3_FIRST_V),a
.no_hit:        ld a,(REPETITION) : or a : jr nz,.next_rep
                ld a,(TMP_VAL0) : and 0xF7 : ld c,a
                ld a,(CUR_T) : or a : jr nz,.ev_cmp
                ld a,c : ld (EV_PRE),a
                jr .next_rep
.ev_cmp:        ld a,(EV_T) : cp 0xFF : jr nz,.next_rep
                ld a,(EV_PRE) : cp c : jr z,.next_rep
                ld a,c : ld (EV_POST),a
                ld a,(CUR_T) : ld (EV_T),a
.next_rep:      ld a,(REPETITION) : inc a : ld (REPETITION),a
                cp SWEEP_REPS : jr nz,.rep
                ld a,(CUR_T) : inc a : ld (CUR_T),a
                cp 64 : jr nz,.cell

                ; B3 FF-LL VV   EV PP>QQ
                ld de,(CUR_SCR)
                ld a,(B3_HIT_CNT) : call print_dec2
                inc de
                ld a,(B3_FIRST_T) : call print_hex_ff
                ld a,'-' : call print_char
                ld a,(B3_LAST_T) : call print_hex_ff
                inc de
                ld a,(B3_FIRST_T) : cp 0xFF : jr z,.no_v
                ld a,(B3_FIRST_V) : call print_hex
                jr .ev
.no_v:          call print_dash2
.ev:            inc de : inc de : inc de
                ld a,(EV_T) : call print_hex_ff
                inc de
                ld a,(EV_PRE) : call print_hex
                ld a,'>' : call print_char
                ld a,(EV_T) : cp 0xFF : jr z,.no_post
                ld a,(EV_POST) : call print_hex
                jr .case_done
.no_post:       call print_dash2

.case_done:     ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
                cp P5_COUNT : jp nz,.case

                xor a : ld (ASIC_PRI),a
                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

; One 1 us bin: returns DCSR read at CUR_T in A
b3_measure:     ld a,0x70 : ld (ASIC_DCSR),a
                ld hl,(CUR_LIST)
                ld a,(CUR_MASK) : ld c,a
                bit 0,c : jr z,.n0
                ld (0x6C00),hl : xor a : ld (0x6C02),a
.n0:            bit 1,c : jr z,.n1
                ld (0x6C04),hl : xor a : ld (0x6C06),a
.n1:            bit 2,c : jr z,.n2
                ld (0x6C08),hl : xor a : ld (0x6C0A),a
.n2:            ld a,144 : ld (ASIC_PRI),a
                ld hl,isr_b3_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                ld a,(CUR_MASK) : ld d,a
                ld a,(CUR_WAIT) : ld e,a
                call b3_wait_a13
                ld a,(TMP_VAL1)
                ret

; =============================================================================
; PAGE 6/6: DMA post-taken REPEAT|LOOP context (A) and channel symmetry (B)
; Enable on L145 t~8 (W0 on L145, W1 L146, W2 L147). Section A rewrites the
; channel SAR between the L147 and L148 DMA slots, so the word fetched on L148
; comes from the redirect list WL = (LOOP, STOP). Both sections then poll DCSR
; once per line. Production-T80 sweep (2026-12-08): the rewrite is valid from
; 28 us before to 28 us after the chosen point (P6_REDIR_DELAY=11).
; =============================================================================
page_loop:      ld hl,running_text : call print_block
                ld hl,p6_cases : ld (CASE_PTR),hl
                xor a : ld (CASE_INDEX),a
.case:          ld hl,(CASE_PTR)
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_LIST),de
                ld a,(hl) : ld (CUR_MASK),a : inc hl
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_SARREG),de
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_REDIR),de
                ld e,(hl) : inc hl : ld d,(hl) : inc hl : ld (CUR_SCR),de
                ld (CASE_PTR),hl

                xor a : ld (REPETITION),a : ld (REC_DF),a
.rep:           call p6_measure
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
                cp P6_COUNT : jp nz,.case

                xor a : ld (ASIC_PRI),a
                call clear_row23
                ld hl,done_text : call print_block
                jp wait_advance

p6_measure:     ld a,0x70 : ld (ASIC_DCSR),a
                ld hl,(CUR_LIST)
                ld ix,(CUR_SARREG)
                ld (ix+0),l : ld (ix+1),h : ld (ix+2),0      ; SAR, PPR=0
                ld a,144 : ld (ASIC_PRI),a
                ld hl,isr_p6_entry : call set_im1
                ld bc,0x7F00 : ld a,0x9E : out (c),a
                ld a,(CUR_MASK) : ld d,a
                ld hl,(CUR_REDIR)
                call p6_wait_a13
                ret

; =============================================================================
; Generated data tables
; =============================================================================
                include "plus_openitems.inc"

; =============================================================================
; A13=1 handlers copied to 0x3000..0x37FF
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
; P1 onset ISR chain (IM1, EI main loop)
; -----------------------------------------------------------------------------
isr_onset:      push af : push bc : push hl
                ld a,(ONSET_STATE)
                or a : jr z,.s0
                dec a : jr z,.s1
                ; state 2 (line 250): restore text-region registers
                ld bc,0xBC01 : out (c),c : ld bc,0xBD28 : out (c),c   ; R1=40
                ld bc,0xBC07 : out (c),c : ld bc,0xBD0E : out (c),c   ; R7=14
                ld bc,0xBC03 : out (c),c : ld bc,0xBD1E : out (c),c   ; R3=0x1E (R3h=1)
                ld bc,0x7F8E : out (c),c                              ; mode 2
                ld hl,0x0000 : ld (0x6400),hl                         ; pen 0 black (text)
                ld a,78 : ld (ASIC_PRI),a
                xor a : ld (ONSET_STATE),a
                ld hl,LIVE_FRAME_CNT : inc (hl)
                jr .out
.s0:            ; state 0 (line 78): mode 1 from next HSYNC, grey field, then R1=64 on line 80
                ld bc,0x7F8D : out (c),c
                ld hl,ONSET_FIELD : ld (0x6400),hl
                ld a,ONSET_R1_DELAY : dec a : jr nz,$-1
                ld bc,0xBC01 : out (c),c : ld bc,0xBD40 : out (c),c   ; R1=64
                ld a,120 : ld (ASIC_PRI),a
                ld a,1 : ld (ONSET_STATE),a
                jr .out
.s1:            ; state 1 (line 120): after the 1-line VSYNC, arm the frame VSYNC
                ld bc,0xBC07 : out (c),c : ld bc,0xBD1E : out (c),c   ; R7=30
                ld bc,0xBC03 : out (c),c : ld bc,0xBD8E : out (c),c   ; R3=0x8E
                ld a,250 : ld (ASIC_PRI),a
                ld a,2 : ld (ONSET_STATE),a
.out:           pop hl : pop bc : pop af
                ei : ret

; -----------------------------------------------------------------------------
; RetroTINK-friendly split kernel (unchanged from plus-followup-20261208)
; -----------------------------------------------------------------------------
split_wait_a13: ei : halt : di : ret
isr_split_entry:
                xor a : ld (ASIC_PRI),a
                ld bc,0x7F00 : ld a,(TOP_LMODE) : out (c),a
                ld a,(TOP_RMODE) : ld c,a
                ld a,(TOP_LMODE) : ld d,a
                ld e,63 : ld b,0x7F : exx
                ld b,0xBC : ld c,3 : ld d,2 : ld e,20 : ld h,0x82 : ld l,14
                ld a,1 : dec a : jr nz,$-1
                call split_64_prep_and_run

                call restore_std_crtc_a13
                ld b,5 : call wait_b_lines
                ld bc,0x7F00 : ld a,(BOT_LMODE) : out (c),a
                ld a,(BOT_RMODE) : ld c,a
                ld a,(BOT_LMODE) : ld d,a
                ld e,63 : ld b,0x7F : exx
                ld b,0xBC : ld c,3 : ld d,2 : ld e,20 : ld h,0x82 : ld l,14
                ld a,14 : dec a : jr nz,$-1
                nop : nop
                call split_64_prep_and_run

                call restore_std_crtc_a13
                di : ret

restore_std_crtc_a13:
                ld a,46 : out (c),a
                dec b : xor a : out (c),a : inc b : ld a,63 : out (c),a
                dec b : ld a,1 : out (c),a : inc b : ld a,40 : out (c),a
                ld b,0x7F : ld a,0x8E : out (c),a
                ld bc,0xBC09 : out (c),c : inc b : ld a,7 : out (c),a
                ret

split_64_prep_and_run:
                ld a,1 : out (c),a : inc b : ld a,28 : out (c),a
                xor a : dec b : out (c),a : inc b
                ld a,31 : out (c),a
                dec b : ld a,9 : out (c),a : inc b : ld a,15 : out (c),a
                dec b : out (c),d : inc b : out (c),l
                ld a,6 : dec a : jr nz,$-1
                ld a,0x8E
                nop : nop : nop : nop
.sl_loop:       out (c),e
                dec b
                out (c),c
                inc b
                out (c),h
                exx
                out (c),c
                nop : nop : nop : nop : nop
                exx
                dec b
                out (c),d
                inc b
                out (c),l
                dec b
                out (c),c
                inc b
                out (c),a
                exx
                out (c),d
                exx
                dec b
                out (c),d
                inc b
                exx
                dec e
                exx
                nop
                jp nz,.sl_loop
                ret

; -----------------------------------------------------------------------------
; P5 DCSR bit-3 sweep ISR. Timing identical to follow-up isr_p3a_entry:
; "ld a,d : nop" and "ld b,e : nop" replace the 2 us "ld a,1" and "ld b,1".
; D = channel mask, E = 1 + swept-line offset.
; -----------------------------------------------------------------------------
b3_wait_a13:    ei : halt : di : ret
isr_b3_entry:   xor a : ld (ASIC_PRI),a
                ld b,3 : djnz $
                ld a,d : nop
                ld (ASIC_DCSR),a
                ld b,e : nop
                call wait_b_lines
                ld a,(CUR_T) : ld c,a
                ld a,63 : sub c : ld l,a : ld h,SLED_BASE >> 8
                call .jump_hl
                ld (TMP_VAL1),a
                ld a,0x70 : ld (ASIC_DCSR),a
                di : ret
.jump_hl:       jp (hl)

; -----------------------------------------------------------------------------
; P6 ISR. D = channel mask, HL = redirect list (0 = none), IX = SAR reg.
; -----------------------------------------------------------------------------
p6_wait_a13:    ei : halt : di : ret
isr_p6_entry:   xor a : ld (ASIC_PRI),a
                ld b,3 : djnz $
                ld a,d : nop
                ld (ASIC_DCSR),a                ; enable on L145 (W0 on L145)
                ld b,2 : call wait_b_lines      ; -> L147, after W2's DMA slot
                ld e,d                          ; wait_b_lines clobbers E
                ld a,P6_REDIR_DELAY : dec a : jr nz,$-1
                ld a,h : or l : jr z,.poll_start
                ld (ix+0),l : ld (ix+1),h       ; SAR := WL
.poll_start:    ld hl,0
                ld c,64
.poll:          ld a,(ASIC_DCSR)                ; 4 us
                ld b,a                          ; 1 us
                and e                           ; 1 us
                jr z,.stopped                   ; 2 us
                inc hl                          ; 2 us
                ld d,11                         ; 2 us
.pad:           dec d : jr nz,.pad              ; 43 us
                nop : nop : nop : nop : nop     ; 5 us
                dec c : jr nz,.poll             ; 4 us -> 64 us
                ld hl,0xFFFF
                ld a,(ASIC_DCSR) : ld b,a
.stopped:       ld (TMP_VAL0),hl
                ld a,b : ld (TMP_VAL2),a
                ld a,0x70 : ld (ASIC_DCSR),a
                di : ret

handler_end:
                assert (handler_end - ISR_BASE) <= 0x800
                ent
