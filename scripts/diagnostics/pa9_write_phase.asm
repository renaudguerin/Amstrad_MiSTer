; PA9 diagnostic cartridge:
;   PA9 = PA8 with Page 0 replaced: DMA enable write phase.
;   Page 0 (Screen 1): DCSR=&06 written by LD (nn),A, LD (HL),A or LD (IX+0),n
;                      around the C53/C54 qualifying boundary that PA8 measured
;                      (Sonic CRTC R0=63, R2=51, R3=0x8C, R9=7, R5=0).
;   Page 1 (Screen 2): IC116 acknowledge split for Sonic's
;                      EI; LD A,&97; LD (&B803),A at A13=0 (982E) & A13=1 (A82E),
;                      swept +-2 chars around L255/C63->L256/C0, plus B20 controls.
;
; Memory map (after cold-boot copy from cartridge bank 0 to RAM 8000-BFFF):
;   0038-003A  IM1 sync jump (into A13=1 RAM at 3000)
;   1000-1001  DMA list A: INT | STOP (0x4030)
;   1010-1013  DMA list B: PAUSE 1 (0x1001), INT | STOP (0x4030)
;   2000-2322  Page 0 timing sled (800 NOPs + DI/RET), A13=1
;   3000-33FF  Copied handlers, sync & arm code, A13=1 (3333 = catchall)
;   4000-7FFF  Plus ASIC register page
;   8000-96FF  Main code, tables & font
;   97E0-983F  Page 1 low-A13 sled + test sequence at 982E (A13=0)
;   A7E0-A83F  Page 1 high-A13 sled + test sequence at A82E (A13=1)
;   B000-B13F  Result records (up to 20 rows x 16 bytes)
;   B800-B8FF  Page 1 IM2 table (I=B8, Sonic layout)
;   BE00-BEFF  Page 0 IM2 table (I=BE, A13=1)
;   BF00-BF7F  Variables (BF00=PAGE, BF01=PAGE_STATUS, BF02=CASE, BF03=REP)
;   BFF0       Stack
;   C000-FFFF  Mode 2 screen RAM

ASIC_PRI       equ 0x6800
ASIC_SPLT      equ 0x6801
ASIC_SSA       equ 0x6802
ASIC_SSCR      equ 0x6804
ASIC_IVR       equ 0x6805
ASIC_DCSR      equ 0x6C0F

DMA_LIST_INT   equ 0x1000
DMA_LIST_PAUSE equ 0x1010
TIMING_A       equ 0x2000
TIMING_A_LEN   equ 800
ISR_BASE       equ 0x3000
ISR_CATCH      equ 0x3333
P1_LOW_SEQ     equ 0x982E          ; A13=0 (stacked continuation = 9831)
P1_HIGH_SEQ    equ 0xA82E          ; A13=1 (stacked continuation = A831)
P1_SLED_MAX    equ 64
RESULTS        equ 0xB000
RESULT_STRIDE  equ 16
IM2_B8         equ 0xB800
IM2_BE         equ 0xBE00
STACK          equ 0xBFF0

; Variables (compatible with plus_hw_probes_sim --overlap protocol)
PAGE           equ 0xBF00
PAGE_STATUS    equ 0xBF01          ; 0x80 published after final render
CASE_INDEX     equ 0xBF02
REPETITION     equ 0xBF03
PATCH_ADDR     equ 0xBF04          ; Page 0 previous 3-byte patch address
REC_PTR        equ 0xBF06          ; current RESULTS row pointer
SCREEN_PTR     equ 0xBF08          ; current Mode 2 screen row base
KEY_ARMED      equ 0xBF0A
CUR_ROWS       equ 0xBF0B
CUR_DCSR       equ 0xBF0C          ; Page 0 DCSR byte to write
CUR_FLAGS      equ 0xBF0D          ; Page 0 case flags
POST_PRI       equ 0xBF0E          ; Page 0 PRI during test window (10 or 255)
REF_PC         equ 0xBF10          ; Page 0 row-0 (PRI=10 REF) stacked PC
P1_ENTRY       equ 0xBF12          ; Page 1 sled entry address (982E/A82E - sled)
P1_KIND        equ 0xBF14          ; Page 1 case kind (0..3)
P1_A13         equ 0xBF15          ; Page 1 A13 flag (0 or 1)
CUR_KIND       equ 0xBF16          ; Page 0 write shape: 0 LD (nn),A  1 LD (HL),A  2 LD (IX+0),n
P0_TARGET      equ 0xBF18          ; Page 0 write target (ASIC_DCSR or DUMMY_WR2)
TRIAL_REC      equ 0xBF20          ; 13 bytes (BF20..BF2C)
ISR_SOURCE     equ 0xBF31
DUMMY_WR       equ 0xBF3E          ; harmless scratch byte for LD (DE),A / dummy write
DUMMY_WR2      equ 0xBF3F

            org 0x8000

; ---- Cold boot: copy 16 KiB cartridge bank 0 to RAM 8000-BFFF.
boot:       di
            ld sp,STACK
            ld bc,0x7F00
            ld a,0xC0 : out (c),a       ; base RAM
            ld a,0x8A : out (c),a       ; mode 2, lower ROM on, upper off
            ld hl,0 : ld de,0x8000 : ld bc,0x4000
            ldir
            jp start

start:      ld bc,0x7F00
            ld a,0x8E : out (c),a       ; both ROMs off
            ld bc,0xF782 : out (c),c    ; PPI A out, B in, C out
            ld bc,0xF600 : out (c),c
            ld bc,0xBC00
            ld hl,unlock_seq
            ld e,17
.unlock:    ld a,(hl) : out (c),a : inc hl
            dec e : jr nz,.unlock
            ld bc,0x7F00
            ld a,0xB8 : out (c),a       ; ASIC register page at 4000-7FFF
            ld a,0x8E : out (c),a
            ld a,START_PAGE : ld (PAGE),a
            xor a : ld (PAGE_STATUS),a : ld (KEY_ARMED),a
            call common_init
            ; Copy A13=1 runtime handlers/sync to 3000-33FF
            ld hl,handler_source : ld de,ISR_BASE : ld bc,handler_end-ISR_BASE
            ldir
            ; Install DMA lists in main RAM (1000 / 1010)
            ld hl,0x4030 : ld (DMA_LIST_INT),hl       ; INT | STOP
            ld hl,0x1001 : ld (DMA_LIST_PAUSE),hl     ; PAUSE 1
            ld hl,0x4030 : ld (DMA_LIST_PAUSE+2),hl   ; INT | STOP
            call install_im2_tables
            call reset_timing_buffers
            jp run_page

common_init:
            ld bc,0x7F00
            ld a,0x8E : out (c),a
            ld a,0x70 : ld (ASIC_DCSR),a
            xor a
            ld (ASIC_PRI),a
            ld (ASIC_SPLT),a
            ld (ASIC_SSA),a : ld (ASIC_SSA+1),a
            ld (ASIC_SSCR),a
            ld (ASIC_IVR),a             ; IVR=0 (auto-clear, base 00)
            ld hl,0x6004 : ld de,8 : ld b,16
.sprites:   ld (hl),a : add hl,de : djnz .sprites
            ld hl,palette : ld de,0x6400 : ld bc,4 : ldir
            ld de,0x6420 : ld bc,2 : ldir
            ld hl,crtc_sonic : call crtc_table
            ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
            ld (hl),0 : ldir
            ret

crtc_table: ld a,(hl) : cp 0xFF : ret z
            ld bc,0xBC00 : out (c),a : inc hl
            ld a,(hl) : inc hl
            ld b,0xBD : out (c),a
            jr crtc_table

; ---- Text and glyph helpers (reusing V5 plus_hw_probes format).
print_block:
            ld a,(hl) : cp 0xFF : ret z
            ld c,0 : rra : jr nc,.plain
            ld c,0xFF
.plain:     inc hl
            ld e,(hl) : inc hl : ld d,(hl) : inc hl
.char:      ld a,(hl) : inc hl
            or a : jr z,print_block
            push hl
            call glyph
            pop hl
            inc de
            jr .char

; A = ASCII char, DE = Mode 2 cell address, C = invert mask (0).
glyph:      push de
            sub 32 : ld l,a : ld h,0
            add hl,hl : add hl,hl : add hl,hl
            push bc
            ld bc,font : add hl,bc
            pop bc
            ld b,8
.row:       ld a,(hl) : xor c : ld (de),a : inc hl
            ld a,d : add a,8 : ld d,a
            djnz .row
            pop de
            ret

print_char: ld c,0 : jp glyph

print_hex:  push af
            rrca : rrca : rrca : rrca
            and 0x0F : call print_nibble
            inc de
            pop af
            and 0x0F
print_nibble:
            and 0x0F : cp 10 : jr c,.digit
            add a,'A'-10 : jr .draw
.digit:     add a,'0'
.draw:      ld c,0 : jp glyph

; Print unsigned byte A (0..99) as two decimal digits at DE.
print_dec2: ld c,'0'
.t:         cp 10 : jr c,.u
            sub 10 : inc c : jr .t
.u:         push af
            ld a,c : call print_char : inc de
            pop af : add a,'0' : jp print_char

; Print signed 16-bit HL as sign + 3 decimal digits at DE (e.g. +004, -002).
print_sdec3:
            bit 7,h : jr z,.pos
            push hl : ld a,'-' : call print_char : inc de : pop hl
            ; negate HL = 0 - HL
            xor a : sub l : ld l,a
            ld a,0 : sbc a,h : ld h,a
            jr .mag
.pos:       push hl : ld a,'+' : call print_char : inc de : pop hl
.mag:       ; clamp to 999
            ld a,h : cp 4 : jr c,.ok
            ld hl,999
.ok:        ld bc,-100 : ld a,'0'-1
.h100:      inc a : add hl,bc : jr c,.h100
            ld bc,100 : add hl,bc
            push hl : call print_char : inc de : pop hl
            ld a,l : jp print_dec2

; Keyboard + joystick fire scan (copied from V5 plus_hw_probes).
scan_any:   ld bc,0xF40E : out (c),c
            ld bc,0xF6C0 : out (c),c
            ld bc,0xF600 : out (c),c
            ld bc,0xF792 : out (c),c
            ld e,0xFF : ld d,0x40
.line:      ld b,0xF6 : out (c),d
            ld b,0xF4 : in a,(c)
            and e : ld e,a
            inc d : ld a,d : cp 0x4A : jr nz,.line
            ld bc,0xF782 : out (c),c
            ld bc,0xF600 : out (c),c
            ld a,e
            ret

; ---- Page lifecycle.
run_page:   di
            ld sp,STACK
            xor a
            ld (PAGE_STATUS),a : ld (CASE_INDEX),a : ld (REPETITION),a
            ld (PATCH_ADDR),a : ld (PATCH_ADDR+1),a
            ld (REF_PC),a : ld (REF_PC+1),a
            call reset_timing_buffers
            call clear_results
            ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
            ld (hl),0 : ldir
            ; Select row count and print page static layout.
            ld a,(PAGE) : or a : jr nz,.p1_cnt
            ld a,P0_ROWS : jr .set_cnt
.p1_cnt:    ld a,P1_ROWS
.set_cnt:   ld (CUR_ROWS),a
            ld a,(PAGE) : ld l,a : ld h,0
            add hl,hl : ld de,page_text_table : add hl,de
            ld e,(hl) : inc hl : ld d,(hl) : ex de,hl
            call print_block
            call render_progress
.case:      ld a,(CUR_ROWS) : ld b,a
            ld a,(CASE_INDEX) : cp b : jr nc,page_done
.trial:     ld a,(PAGE) : or a : jr nz,.run_p1
            call prepare_p0_trial
            call arm_trial
            call commit_trial
            call render_p0_record
            jr .next_rep
.run_p1:    call prepare_p1_trial
            call arm_trial
            call commit_trial
            call render_p1_record
.next_rep:  ld a,(REPETITION) : inc a : ld (REPETITION),a
            call render_progress
            ld a,(REPETITION) : cp 8 : jr nz,.trial
            xor a : ld (REPETITION),a
            ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
            jr .case

page_done:  ld hl,done_text : call print_block
            ld a,0x80 : ld (PAGE_STATUS),a ; publish only after final render
wait_key:   call scan_any
            inc a : jr nz,.pressed
            ld a,1 : ld (KEY_ARMED),a
            jr wait_key
.pressed:   ld a,(KEY_ARMED) : or a : jr z,wait_key
            xor a : ld (KEY_ARMED),a
            ld a,(PAGE) : xor 1 : ld (PAGE),a
            jp run_page

reset_timing_buffers:
            ; Page 0 sled at 2000 (800 NOPs + DI + RET; EI patched at 2000)
            ld hl,TIMING_A : ld de,TIMING_A+1 : ld bc,TIMING_A_LEN-1
            ld (hl),0 : ldir
            ld a,0xFB : ld (TIMING_A),a               ; EI at offset 0
            ld a,0xF3 : ld (TIMING_A+TIMING_A_LEN),a  ; DI
            ld a,0xC9 : ld (TIMING_A+TIMING_A_LEN+1),a; RET
            ; Page 1 low-A13 sled at 982E - P1_SLED_MAX
            ld hl,P1_LOW_SEQ-P1_SLED_MAX
            ld de,P1_LOW_SEQ-P1_SLED_MAX+1
            ld bc,P1_SLED_MAX+15
            ld (hl),0 : ldir
            ; Page 1 high-A13 sled at A82E - P1_SLED_MAX
            ld hl,P1_HIGH_SEQ-P1_SLED_MAX
            ld de,P1_HIGH_SEQ-P1_SLED_MAX+1
            ld bc,P1_SLED_MAX+15
            ld (hl),0 : ldir
            ret

clear_results:
            ld hl,RESULTS : ld b,20
.row:       ld (hl),0 : inc hl              ; +0 N
            ld (hl),0 : inc hl              ; +1 PC1_LO
            ld (hl),0 : inc hl              ; +2 PC1_HI
            ld (hl),0 : inc hl              ; +3 FLAGS
            ld (hl),0xFF : inc hl           ; +4 V1
            ld (hl),0xFF : inc hl           ; +5 S1
            ld (hl),0xFF : inc hl           ; +6 V2 / B803_IN
            ld (hl),0xFF : inc hl           ; +7 S2 / B803_POST
            ld (hl),0xFF : inc hl           ; +8 POST_DCSR
            ld (hl),0 : inc hl              ; +9
            ld (hl),0 : inc hl              ; +10
            ld (hl),0 : inc hl              ; +11
            ld (hl),0 : inc hl              ; +12
            ld (hl),0 : inc hl              ; +13 DIFF
            ld (hl),0 : inc hl              ; +14 REP
            ld (hl),0 : inc hl              ; +15 reserved
            djnz .row
            ret

install_im2_tables:
            ; Page 0 table at BE00 (A13=1)
            ld hl,IM2_BE : ld de,IM2_BE+1 : ld bc,255
            ld (hl),0x33 : ldir
            ld hl,p0_vector_words : ld de,IM2_BE : ld bc,8 : ldir
            ; Page 1 table at B800 (Sonic I=B8)
            ld hl,IM2_B8 : ld de,IM2_B8+1 : ld bc,255
            ld (hl),0x33 : ldir
            ld hl,p1_vector_words : ld de,IM2_B8 : ld bc,8 : ldir
            ret

render_progress:
            ld hl,progress_text : call print_block
            ld a,(CASE_INDEX) : ld de,0xC73F : call print_hex
            ld a,(REPETITION) : ld de,0xC747 : jp print_hex

; ---- Shared trial record preparation & commit.
init_trial_rec:
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            add hl,hl : add hl,hl : add hl,hl : add hl,hl
            ld de,RESULTS : add hl,de : ld (REC_PTR),hl
            ld hl,TRIAL_REC : ld de,TRIAL_REC+1 : ld bc,12
            ld (hl),0 : ldir
            ld hl,TRIAL_REC+4 : ld de,TRIAL_REC+5 : ld bc,4
            ld (hl),0xFF : ldir
            ret

commit_trial:
            ld hl,(REC_PTR)
            ld a,(REPETITION) : or a : jr nz,.cmp
            ex de,hl : ld hl,TRIAL_REC : ld bc,13 : ldir
            ; On Page 0 row 0 (PRI=10 REF), capture REF_PC for all rows.
            ld a,(PAGE) : or a : jr nz,.done
            ld a,(CASE_INDEX) : or a : jr nz,.done
            ld hl,(TRIAL_REC+1) : ld (REF_PC),hl
            jr .done
.cmp:       ld de,TRIAL_REC : ld b,13
.loop:      ld a,(de) : cp (hl) : jr nz,.diff
            inc de : inc hl : djnz .loop
            jr .done
.diff:      ld hl,(REC_PTR) : ld de,13 : add hl,de
            inc (hl)
.done:      ld hl,(REC_PTR) : ld de,14 : add hl,de
            ld a,(REPETITION) : inc a : ld (hl),a
            ret

; ---- Page 0 (DMA enable aperture) trial preparation.
prepare_p0_trial:
            di
            call init_trial_rec
            ; Unpatch the previous write instruction (up to 4 bytes) in TIMING_A.
            ; The sled is NOPs, so clearing a byte past a shorter patch is harmless.
            ld hl,(PATCH_ADDR) : ld a,h : or l : jr z,.unpatched
            ld (hl),0 : inc hl : ld (hl),0 : inc hl : ld (hl),0 : inc hl : ld (hl),0
.unpatched:
            ; Load case parameters
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            ld de,p0_dcsr_table : add hl,de : ld a,(hl) : ld (CUR_DCSR),a
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            ld de,p0_flags_table : add hl,de : ld a,(hl) : ld (CUR_FLAGS),a
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            ld de,p0_kind_table : add hl,de : ld a,(hl) : ld (CUR_KIND),a
            ; Target: DCSR, or the dummy byte for a PRI=10 reference
            ld hl,ASIC_DCSR
            ld a,(CUR_FLAGS) : bit 0,a : jr z,.target_ok
            ld hl,DUMMY_WR2
.target_ok: ld (P0_TARGET),hl
            ; Patch the write instruction at TIMING_A + offset
            ld a,(CASE_INDEX) : add a,a : ld l,a : ld h,0
            ld de,p0_offset_table : add hl,de
            ld e,(hl) : inc hl : ld d,(hl)
            ld hl,TIMING_A : add hl,de
            ld (PATCH_ADDR),hl
            ld a,(CUR_KIND) : or a : jr z,.k_nn
            dec a : jr z,.k_hl
            ld (hl),0xDD : inc hl          ; LD (IX+0),n
            ld (hl),0x36 : inc hl
            ld (hl),0x00 : inc hl
            ld a,(CUR_DCSR) : ld (hl),a
            jr .patched
.k_hl:      ld (hl),0x77                   ; LD (HL),A
            jr .patched
.k_nn:      ld (hl),0x32 : inc hl          ; LD (nn),A
            ld de,(P0_TARGET)
            ld (hl),e : inc hl : ld (hl),d
.patched:   ld a,(CUR_FLAGS) : bit 0,a
            ld a,255 : jr z,.set_pri
            ld a,10
.set_pri:   ld (POST_PRI),a
            ; Disable all DMA, clear flags, arm SAR1/SAR2/PPR1/PPR2
            ld a,0x70 : ld (ASIC_DCSR),a
            ld hl,DMA_LIST_INT
            ld a,(CUR_FLAGS) : bit 1,a : jr z,.list_ok
            ld hl,DMA_LIST_PAUSE
.list_ok:   ld (0x6C04),hl                 ; SAR1
            ld (0x6C08),hl                 ; SAR2
            xor a
            ld (0x6C06),a                  ; PPR1=0
            ld (0x6C0A),a                  ; PPR2=0
            ld (ASIC_IVR),a                ; IVR=0 (auto-clear)
            ; Sync via PRI=2 in IM1 (handler at A13=1)
            ld bc,0x7F00 : ld a,0x9E : out (c),a ; MRER reset
            ld a,2 : ld (ASIC_PRI),a
            ld a,0xC3 : ld (0x0038),a
            ld hl,im1_sync_p0 : ld (0x0039),hl
            ; HL and IX carry the target through arm_trial and the IM1 sync
            ; handler (neither touches them), so the calibrated path from the
            ; PRI=2 sync to the sled is unchanged.
            ld hl,(P0_TARGET) : ld ix,(P0_TARGET)
            im 1
            ret

; ---- Page 1 (IC116 acknowledge split) trial preparation.
prepare_p1_trial:
            di
            call init_trial_rec
            ; Restore IM2 table entry B802/B803 (self-write safe!)
            ld hl,isr_b_vec02 : ld (IM2_B8+2),hl
            ; Read case kind, A13, sled length
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            ld de,p1_kind_table : add hl,de : ld a,(hl) : ld (P1_KIND),a
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            ld de,p1_a13_table : add hl,de : ld a,(hl) : ld (P1_A13),a
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            ld de,p1_sled_table : add hl,de : ld c,(hl) ; C = sled_nops
            ; Pick sequence base (982E or A82E)
            ld hl,P1_LOW_SEQ
            ld a,(P1_A13) : or a : jr z,.base_ok
            ld hl,P1_HIGH_SEQ
.base_ok:   ; Compute entry = seq_base - sled_nops
            push hl
            ld b,0 : or a : sbc hl,bc
            ld (P1_ENTRY),hl
            pop hl
            ; Write the 9-byte sequence at seq_base (982E or A82E)
            ld a,(P1_KIND)
            or a : jr z,.seq_sonic
            cp 1 : jr z,.seq_wrde
            cp 2 : jr z,.seq_halt
            ; kind 3: EI; NOP; NOP; NOPx4; DI; RET
            ld de,seq_nop : jr .copy_seq
.seq_sonic: ld de,seq_sonic : jr .copy_seq
.seq_wrde:  ld de,seq_wrde : jr .copy_seq
.seq_halt:  ld de,seq_halt
.copy_seq:  ex de,hl                       ; HL=src, DE=seq_base
            ld bc,9 : ldir
            ; Disable all DMA, IVR=0, sync on PRI=250
            ld a,0x70 : ld (ASIC_DCSR),a
            xor a : ld (ASIC_IVR),a
            ld bc,0x7F00 : ld a,0x9E : out (c),a
            ld a,250 : ld (ASIC_PRI),a
            ld a,0xC3 : ld (0x0038),a
            ld hl,im1_sync_p1 : ld (0x0039),hl
            im 1
            ret

seq_sonic:  db 0xFB, 0x3E, 0x97, 0x32, 0x03, 0xB8, 0x00, 0xF3, 0xC9
seq_wrde:   db 0xFB, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF3, 0xC9
seq_halt:   db 0xFB, 0x76, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF3, 0xC9
seq_nop:    db 0xFB, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF3, 0xC9

; ---- Page 0 record renderer.
; Header at row 2, col 2:
;   CASE            LN  C0   DT   N  V1 S1  V2 S2  PO  DF RP FL
; Rows start at screen row 3 (3 + CASE_INDEX).
; Compute SCREEN_PTR = 0xC000 + row * 80.
calc_row_ptr:
            ; Input A = screen row (0..24), Output HL = 0xC000 + A*80
            ld l,a : ld h,0
            add hl,hl : add hl,hl : add hl,hl : add hl,hl ; *16
            ld d,h : ld e,l
            add hl,hl : add hl,hl                         ; *64
            add hl,de                                     ; *80
            ld de,0xC000 : add hl,de
            ld (SCREEN_PTR),hl
            ret

render_p0_record:
            ld a,(CASE_INDEX) : add a,3 : call calc_row_ptr
            ; Check N == 0 -> print dashes for LN, C0, DT
            ld hl,(REC_PTR) : ld a,(hl) : or a : jr nz,.has_irq
            ld hl,(SCREEN_PTR) : ld de,18 : add hl,de : ex de,hl
            ld a,'-' : call print_char : inc de : ld a,'-' : call print_char
            ld hl,(SCREEN_PTR) : ld de,22 : add hl,de : ex de,hl
            ld a,'-' : call print_char : inc de : ld a,'-' : call print_char
            ld hl,(SCREEN_PTR) : ld de,26 : add hl,de : ex de,hl
            ld b,4
.dash:      push bc : ld a,'-' : call print_char : inc de : pop bc : djnz .dash
            jr .hex_fields
.has_irq:   ; dt = PC1 - REF_PC
            ld hl,(REC_PTR) : inc hl
            ld e,(hl) : inc hl : ld d,(hl)  ; DE = PC1
            ld hl,(REF_PC)
            ex de,hl                        ; HL = PC1, DE = REF_PC
            or a : sbc hl,de                ; HL = signed dt
            push hl                         ; save dt for DT column
            ; pos = dt + 52
            ld de,52 : add hl,de            ; HL = pos
            ; LN = pos / 64 (assume 0 <= pos < 512; if negative, show -1)
            bit 7,h : jr z,.pos_ok
            ld hl,(SCREEN_PTR) : ld de,18 : add hl,de : ex de,hl
            ld a,'-' : call print_char : inc de : ld a,'1' : call print_char
            ld hl,(SCREEN_PTR) : ld de,22 : add hl,de : ex de,hl
            ld a,'?' : call print_char : inc de : ld a,'?' : call print_char
            jr .print_dt
.pos_ok:    ; LN = (HL >> 6), C0 = (L & 63)
            push hl
            ; shift HL right 6 bits: (H<<2) | (L>>6)
            ld a,l : rlca : rlca : and 0x03 : ld b,a
            ld a,h : add a,a : add a,a : or b
            push af
            ld hl,(SCREEN_PTR) : ld de,18 : add hl,de : ex de,hl
            ld a,'+' : call print_char : inc de
            pop af : add a,'0' : call print_char
            pop hl
            ld a,l : and 0x3F
            push af
            ld hl,(SCREEN_PTR) : ld de,22 : add hl,de : ex de,hl
            pop af : call print_dec2
.print_dt:  pop hl                          ; HL = signed dt
            push hl
            ld hl,(SCREEN_PTR) : ld de,26 : add hl,de : ex de,hl
            pop hl : call print_sdec3
.hex_fields:
            ; N at col 32
            ld hl,(REC_PTR) : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,32 : add hl,de : ex de,hl
            call print_hex
            ; V1 at col 35, S1 at col 38
            ld hl,(REC_PTR) : ld de,4 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,35 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,5 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,38 : add hl,de : ex de,hl
            call print_hex
            ; V2 at col 42, S2 at col 45
            ld hl,(REC_PTR) : ld de,6 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,42 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,7 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,45 : add hl,de : ex de,hl
            call print_hex
            ; PO (POST_DCSR) at col 49
            ld hl,(REC_PTR) : ld de,8 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,49 : add hl,de : ex de,hl
            call print_hex
            ; DF at col 53, RP at col 56, FL at col 59
            ld hl,(REC_PTR) : ld de,13 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,53 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,14 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,56 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,3 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,59 : add hl,de : ex de,hl
            jp print_hex

; ---- Page 1 record renderer.
; Header at row 3, col 2:
;   CASE             N  VEC TAG  DCSR   PC   B3I B3P  PO  DF RP FL
render_p1_record:
            ld a,(CASE_INDEX) : ld l,a : ld h,0
            ld de,p1_srow_table : add hl,de : ld a,(hl)
            call calc_row_ptr
            ; N at col 19
            ld hl,(REC_PTR) : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,19 : add hl,de : ex de,hl
            call print_hex
            ; VEC at col 22
            ld hl,(REC_PTR) : ld de,4 : add hl,de : ld a,(hl)
            push af
            ld hl,(SCREEN_PTR) : ld de,22 : add hl,de : ex de,hl
            call print_hex
            ; TAG (3 chars) at col 26
            pop af
            ld hl,tag_none
            cp 0xFF : jr z,.tag_ok
            ld hl,tag_ras : cp 0x06 : jr z,.tag_ok
            ld hl,tag_spl : cp 0x04 : jr z,.tag_ok
            ld hl,tag_v00 : cp 0x00 : jr z,.tag_ok
            ld hl,tag_v02 : cp 0x02 : jr z,.tag_ok
            ld hl,tag_oth
.tag_ok:    push hl
            ld hl,(SCREEN_PTR) : ld de,26 : add hl,de : ex de,hl
            pop hl
            ld b,3
.tag_loop:  push bc : push hl
            ld a,(hl) : call print_char : inc de
            pop hl : inc hl : pop bc : djnz .tag_loop
            ; DCSR (S1) at col 31
            ld hl,(REC_PTR) : ld de,5 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,31 : add hl,de : ex de,hl
            call print_hex
            ; PC (16-bit hex) at col 36
            ld hl,(REC_PTR) : ld de,2 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,36 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,1 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,38 : add hl,de : ex de,hl
            call print_hex
            ; B3I at col 42, B3P at col 46
            ld hl,(REC_PTR) : ld de,6 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,42 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,7 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,46 : add hl,de : ex de,hl
            call print_hex
            ; PO (POST_DCSR) at col 50
            ld hl,(REC_PTR) : ld de,8 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,50 : add hl,de : ex de,hl
            call print_hex
            ; DF at col 54, RP at col 57, FL at col 60
            ld hl,(REC_PTR) : ld de,13 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,54 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,14 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,57 : add hl,de : ex de,hl
            call print_hex
            ld hl,(REC_PTR) : ld de,3 : add hl,de : ld a,(hl)
            ld hl,(SCREEN_PTR) : ld de,60 : add hl,de : ex de,hl
            jp print_hex

tag_ras:    db "RAS"
tag_spl:    db "SPL"
tag_v00:    db "V00"
tag_v02:    db "V02"
tag_oth:    db "OTH"
tag_none:   db "---"

            include "pa9_write_phase.inc"

; ---- Copied A13=1 runtime code at 3000-33FF.
handler_source:
            disp ISR_BASE

; Sync on PRI via HALT in A13=1 RAM.
arm_trial:  ei : halt : di : ret

; ---- Page 0 sync handler (entered at PRI=2, L2/C52, under DI).
im1_sync_p0:
            push af : push bc : push de : push hl
            ld a,(POST_PRI) : ld (ASIC_PRI),a
            ld a,high(IM2_BE) : ld i,a
            im 2
            ld a,(CUR_DCSR)
            call TIMING_A
            ; Read POST_DCSR, then disarm DMA and reset PRI
            ld a,(ASIC_DCSR) : ld (TRIAL_REC+8),a
            ld a,0x70 : ld (ASIC_DCSR),a
            ld a,2 : ld (ASIC_PRI),a
            im 1
            pop hl : pop de : pop bc : pop af
            di
            ret

; ---- Page 1 sync handler (entered at PRI=250, L250/C52, under DI).
im1_sync_p1:
            push af : push bc : push de : push hl
            ld a,0xFF : ld (ASIC_PRI),a     ; PRI=&FF will fire at L255/C52 under DI
            ld a,high(IM2_B8) : ld i,a
            im 2
            ; Coarse delay under DI (~5 scanlines, past L255/C52 so PRI=FF is pending)
            ld b,P1_COARSE
.wait1:     djnz .wait1
            ; Additional fixed fine delay (two 16-cycle loops? No, simple B loop!)
            ld b,P1_COARSE
.wait2:     djnz .wait2
            ld b,P1_COARSE
.wait3:     djnz .wait3
            ld de,DUMMY_WR
            ld hl,(P1_ENTRY)
            call .call_hl
            ; Record B803 after return and POST_DCSR
            ld a,(IM2_B8+3) : ld (TRIAL_REC+7),a
            ld a,(ASIC_DCSR) : ld (TRIAL_REC+8),a
            ld a,250 : ld (ASIC_PRI),a
            im 1
            pop hl : pop de : pop bc : pop af
            di
            ret
.call_hl:   jp (hl)

; ---- Page 0 IM2 handlers (auto-clear IVR=0, A13=1).
isr_a_vec00:
            push af : push bc : push de : push hl
            xor a : call isr_a_record : jp isr_a_exit
isr_a_vec02:
            push af : push bc : push de : push hl
            ld a,2 : call isr_a_record : jp isr_a_exit
isr_a_vec04:
            push af : push bc : push de : push hl
            ld a,4 : call isr_a_record : jp isr_a_exit
isr_a_vec06:
            push af : push bc : push de : push hl
            ld a,6 : call isr_a_record : jp isr_a_exit
isr_a_catch:
            push af : push bc : push de : push hl
            ld a,0xFF : call isr_a_record : jp isr_a_exit

isr_a_record:
            ld (ISR_SOURCE),a
            ; Flag unexpected vectors (anything other than 00, 02, 06)
            cp 0 : jr z,.ok
            cp 2 : jr z,.ok
            cp 6 : jr z,.ok
            ld a,(TRIAL_REC+3) : or 2 : ld (TRIAL_REC+3),a
.ok:        ld a,(TRIAL_REC) : ld b,a : inc a : ld (TRIAL_REC),a
            ld a,b : or a : jr nz,.second
            ; First IRQ: capture stacked PC at SP+10, V1, S1
            ld hl,10 : add hl,sp
            ld e,(hl) : inc hl : ld d,(hl)
            ld (TRIAL_REC+1),de
            ld a,(ISR_SOURCE) : ld (TRIAL_REC+4),a
            ld a,(ASIC_DCSR) : ld (TRIAL_REC+5),a
            ret
.second:    cp 1 : jr nz,.overflow
            ld a,(ISR_SOURCE) : ld (TRIAL_REC+6),a
            ld a,(ASIC_DCSR) : ld (TRIAL_REC+7),a
            ret
.overflow:  ld a,(TRIAL_REC+3) : or 1 : ld (TRIAL_REC+3),a
            ret

isr_a_exit: ld a,(TRIAL_REC) : cp 4 : jr nc,.storm
            pop hl : pop de : pop bc : pop af
            ei : reti
.storm:     pop hl : pop de : pop bc : pop af
            di : reti

; ---- Page 1 IM2 handlers (IVR=0, I=B8, distinct 04 and 06 handlers).
isr_b_vec00:
            push af : push bc : push de : push hl
            xor a : call isr_b_record : jp isr_b_exit
isr_b_vec02:
            push af : push bc : push de : push hl
            ld a,2 : call isr_b_record : jp isr_b_exit
isr_b_vec04:
            push af : push bc : push de : push hl
            ld a,4 : call isr_b_record : jp isr_b_exit
isr_b_vec06:
            push af : push bc : push de : push hl
            ld a,6 : call isr_b_record : jp isr_b_exit
isr_b_catch:
            push af : push bc : push de : push hl
            ld a,0xFF : call isr_b_record : jp isr_b_exit

isr_b_record:
            ld (ISR_SOURCE),a
            cp 4 : jr z,.ok
            cp 6 : jr z,.ok
            ld a,(TRIAL_REC+3) : or 2 : ld (TRIAL_REC+3),a
.ok:        ld a,(TRIAL_REC) : ld b,a : inc a : ld (TRIAL_REC),a
            ld a,b : or a : jr nz,.overflow
            ; First IRQ: capture stacked PC at SP+10, V1, S1, B803_IN
            ld hl,10 : add hl,sp
            ld e,(hl) : inc hl : ld d,(hl)
            ld (TRIAL_REC+1),de
            ld a,(ISR_SOURCE) : ld (TRIAL_REC+4),a
            ld a,(ASIC_DCSR) : ld (TRIAL_REC+5),a
            ld a,(IM2_B8+3) : ld (TRIAL_REC+6),a
            ret
.overflow:  ld a,(TRIAL_REC+3) : or 1 : ld (TRIAL_REC+3),a
            ret

isr_b_exit: ld a,(TRIAL_REC) : cp 2 : jr nc,.storm
            pop hl : pop de : pop bc : pop af
            ei : reti
.storm:     pop hl : pop de : pop bc : pop af
            di : reti

; Shared catchall dispatcher (dispatches by PAGE)
isr_catchall:
            push af
            ld a,(PAGE) : or a : jr nz,.p1
            pop af : jp isr_a_catch
.p1:        pop af : jp isr_b_catch

p0_vector_words:
            dw isr_a_vec00, isr_a_vec02, isr_a_vec04, isr_a_vec06
p1_vector_words:
            dw isr_b_vec00, isr_b_vec02, isr_b_vec04, isr_b_vec06

            ds ISR_CATCH-$, 0
            assert $ == ISR_CATCH
            jp isr_catchall
handler_end:
            ent

            assert ISR_CATCH+3 <= 0x3400
            assert TIMING_A+TIMING_A_LEN+2 <= ISR_BASE
            assert $ <= 0x9700
