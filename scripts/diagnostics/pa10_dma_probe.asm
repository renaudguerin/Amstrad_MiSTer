; PA10: phase and boundary measurements on a cold CPC Plus.
; PA9's RAM boot, IM1 PRI anchor and Mode 2 display conventions.
; DMA lists at &1000, timing sled at &2000, handlers at &3000. The code
; and tables live at &8000 below &B000, with ASIC page at &4000.
; B000-B3FF holds up to 64 sixteen-byte overlap records. BF00-BF03 are
; the plus_hw_probes_sim page/status/case/repetition protocol.
; Record bytes 0..3: four sampled DCSR bytes, or LE16 STOP-line delta
; (or REF stacked PC), DCSR, zero. Byte 4: disagreements. Byte 5: trials.
; DCSR samples retain all DMA bits (mask 77), excluding raster status.
; Writes and reads during the phase trials run with interrupts disabled.

ASIC_PRI       equ 0x6800
ASIC_SPLT      equ 0x6801
ASIC_SSA       equ 0x6802
ASIC_SSCR      equ 0x6804
ASIC_IVR       equ 0x6805
ASIC_DCSR      equ 0x6C0F

TIMING_A       equ 0x2000
TIMING_LEN     equ 512
ARM_PATCH      equ TIMING_A+310
SAMPLE_PATCH   equ TIMING_A+475
ISR_BASE       equ 0x3000
ISR_CATCH      equ 0x3333
IM2_BE         equ 0xBE00
RESULTS        equ 0xB000
STACK          equ 0xBFF0

PAGE           equ 0xBF00
PAGE_STATUS    equ 0xBF01
CASE_INDEX     equ 0xBF02
REPETITION     equ 0xBF03
KEY_ARMED      equ 0xBF04
CUR_ROWS       equ 0xBF05
REC_PTR        equ 0xBF06
CASES_PTR      equ 0xBF08
POST_PRI       equ 0xBF0A
SYNC_PRI       equ 0xBF0B
LAST_PATCH     equ 0xBF0C

; The generated descriptors are 18 bytes, in this order.
CASE_DATA      equ 0xBF10
LIST0          equ CASE_DATA+0
LIST1          equ CASE_DATA+2
LIST2          equ CASE_DATA+4
TARGET         equ CASE_DATA+6
OFFSET         equ CASE_DATA+8
SCREEN         equ CASE_DATA+10
PPR0           equ CASE_DATA+12
ENABLE         equ CASE_DATA+13
WR_VALUE       equ CASE_DATA+14
SHAPE          equ CASE_DATA+15
MODE           equ CASE_DATA+16
CASE_SIZE      equ 18
TRIAL_REC      equ 0xBF28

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
            ld hl,dma_lists : ld de,0x1000 : ld bc,dma_lists_end-dma_lists
            ldir
            call install_im2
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

run_page:   di
            xor a : ld (PAGE_STATUS),a : ld (CASE_INDEX),a : ld (REPETITION),a
            ld hl,TIMING_A : ld de,TIMING_A+1 : ld bc,TIMING_LEN-1
            ld (hl),a : ldir
            ld hl,ARM_PATCH : ld (LAST_PATCH),hl
            ld a,2 : ld (SYNC_PRI),a
            ld hl,RESULTS : ld de,RESULTS+1 : ld bc,RESULT_ROWS*16-1
            ld (hl),0 : ldir
            ld hl,0xC000 : ld de,0xC001 : ld bc,0x3FFF
            ld (hl),0 : ldir
            ld a,(PAGE) : ld l,a : ld h,0
            ld de,page_counts : add hl,de : ld a,(hl) : ld (CUR_ROWS),a
            ld a,(PAGE) : add a,a : ld c,a : ld b,0
            ld hl,page_case_table : add hl,bc
            ld e,(hl) : inc hl : ld d,(hl) : ld (CASES_PTR),de
            ld hl,page_text_table : add hl,bc
            ld e,(hl) : inc hl : ld d,(hl) : ex de,hl
            call print_block
            ld hl,progress_text : call print_block
            ld hl,RESULTS : ld (REC_PTR),hl
.case:      ld hl,(CASES_PTR) : ld de,CASE_DATA : ld bc,CASE_SIZE : ldir
            ld (CASES_PTR),hl
.trial:     call prepare_trial
            call arm_trial
            call commit_trial
            ld a,(REPETITION) : inc a : ld (REPETITION),a
            cp REPS : jr nz,.trial
            call render_record
            ld hl,(REC_PTR) : ld de,16 : add hl,de : ld (REC_PTR),hl
            xor a : ld (REPETITION),a
            ld a,(CASE_INDEX) : inc a : ld (CASE_INDEX),a
            ld b,a : ld a,(CUR_ROWS) : cp b : jr nz,.case
            ld hl,done_text : call print_block
            ld a,0x80 : ld (PAGE_STATUS),a
wait_key:   call scan_any
            inc a : jr nz,.pressed
            ld a,1 : ld (KEY_ARMED),a
            jr wait_key
.pressed:   ld a,(KEY_ARMED) : or a : jr z,wait_key
            xor a : ld (KEY_ARMED),a
            ld a,(PAGE) : inc a : cp PAGE_COUNT : jr c,.advance
            xor a
.advance:   ld (PAGE),a : jp run_page

install_im2:
            ld hl,IM2_BE : ld de,IM2_BE+1 : ld bc,255
            ld (hl),0x33 : ldir
            ld hl,isr_ref : ld (IM2_BE+6),hl
            ret

prepare_trial:
            ld hl,TRIAL_REC : ld de,TRIAL_REC+1 : ld bc,3
            ld (hl),0 : ldir
            ld a,0x70 : ld (ASIC_DCSR),a
            ld hl,(LIST0) : ld (0x6C00),hl
            ld hl,(LIST1) : ld (0x6C04),hl
            ld hl,(LIST2) : ld (0x6C08),hl
            xor a : ld (0x6C06),a : ld (0x6C0A),a : ld (ASIC_IVR),a
            ld a,(PPR0) : ld (0x6C02),a

            ld hl,(LAST_PATCH)
            ld (hl),0 : inc hl : ld (hl),0 : inc hl : ld (hl),0 : inc hl : ld (hl),0
            xor a : ld (TIMING_A),a : ld (SAMPLE_PATCH-1),a
            ld a,(MODE) : or a : ld a,255 : jr nz,.pri
            ld a,0xFB : ld (TIMING_A),a  ; EI only for the PRI reference
            ld a,(SYNC_PRI) : add a,8
.pri:       ld (POST_PRI),a

            ; EX AF,AF' / LD A,n / LD (&6C0F),A / EX AF,AF'.
            ; Keep this 8-us patch even when arming no channels.
            ld hl,arm_bytes : ld de,ARM_PATCH : ld bc,7 : ldir
            ld a,(ENABLE) : ld (ARM_PATCH+2),a

            ld de,(OFFSET) : ld hl,TIMING_A : add hl,de
            ld (LAST_PATCH),hl
            ld a,(SHAPE) : or a : jr z,.nn
            dec a : jr z,.hl
            ld (hl),0xDD : inc hl : ld (hl),0x36 : inc hl
            ld (hl),0 : inc hl : ld a,(WR_VALUE) : ld (hl),a
            jr .sampler
.hl:        ld (hl),0x77 : jr .sampler
.nn:        ld (hl),0x32 : inc hl
            ld de,(TARGET) : ld (hl),e : inc hl : ld (hl),d
.sampler:
            ; Equal sampler phase for all shapes: NN and HL cost one
            ; microsecond beyond their byte counts, IX costs two.
            ld hl,SAMPLE_PATCH
            ld a,(SHAPE) : cp 2 : jr nz,.dest
            dec hl
.dest:      ld de,sample_ref
            ld a,(MODE) : or a : jr z,.patch
            ld de,sample_short
            dec a : jr z,.patch
            ld de,sample_long
.patch:     ld (hl),0xC3 : inc hl : ld (hl),e : inc hl : ld (hl),d

            ld bc,0x7F00 : ld a,0x9E : out (c),a
            ld a,(SYNC_PRI) : ld (ASIC_PRI),a
            ld a,0xC3 : ld (0x0038),a
            ld hl,im1_sync : ld (0x0039),hl
            ld hl,(TARGET) : ld ix,(TARGET)
            im 1
            ret

arm_bytes:  ex af,af' : ld a,0 : ld (ASIC_DCSR),a : ex af,af'

commit_trial:
            ld hl,(REC_PTR)
            ld a,(REPETITION) : or a : jr nz,.compare
            ex de,hl : ld hl,TRIAL_REC : ld bc,4 : ldir
            jr .count
.compare:   ld de,TRIAL_REC : ld b,4
.loop:      ld a,(de) : cp (hl) : jr nz,.diff
            inc de : inc hl : djnz .loop
            jr .count
.diff:      ld hl,(REC_PTR) : ld de,4 : add hl,de : inc (hl)
.count:     ld hl,(REC_PTR) : ld de,5 : add hl,de : inc (hl)
            ret

render_record:
            ld ix,(REC_PTR)
            ld de,(SCREEN)
            ld a,(MODE) : cp 1 : jr z,.samples
            ld a,(ix+1) : call print_hex : inc de
            ld a,(ix+0) : call print_hex : inc de : inc de
            ld a,(ix+2) : call print_hex : jr .df
.samples:   ld a,(ix+0) : call print_hex : inc de : inc de
            ld a,(ix+1) : call print_hex : inc de : inc de
            ld a,(ix+2) : call print_hex : inc de : inc de
            ld a,(ix+3) : call print_hex
.df:        inc de : inc de
            ld a,(ix+4) : jp print_hex

            include "pa10_dma_probe.inc"

handler_source:
            disp ISR_BASE

arm_trial:  ei : halt : di : ret

; This preamble matches PA9 up to the call, including the saved registers
; and indexed target set up before the sync. The write offsets use its scale.
im1_sync:   push af : push bc : push de : push hl
            ld a,(POST_PRI) : ld (ASIC_PRI),a
            ld a,high(IM2_BE) : ld i,a
            im 2
            ld a,(WR_VALUE)
            call TIMING_A
            ld a,0x70 : ld (ASIC_DCSR),a
            ; Park PRI at the old anchor while preparing the next trial.
            ; Use equivalent RA phases at L2, L50, ... L242 to fit several
            ; trials per frame. Screen L10 is relative to each PRI anchor.
            ld a,(SYNC_PRI) : ld (ASIC_PRI),a
            add a,48 : jr nc,.next
            ld a,2
.next:      ld (SYNC_PRI),a
            im 1
            pop hl : pop de : pop bc : pop af
            di : ret

isr_ref:    push af : push hl
            ld hl,4 : add hl,sp
            ld a,(hl) : ld (TRIAL_REC),a : inc hl
            ld a,(hl) : ld (TRIAL_REC+1),a
            ld a,(ASIC_DCSR) : ld (TRIAL_REC+2),a
            pop hl : pop af
            reti
sample_ref: di : ret

; Sample once each line, far from DMA's fetch/execute and the CPU test
; write. Acknowledge the sticky DMA INT bits by W1C with the observed enables
; carried through. This preserves STOP and distinguishes recurring INTs.
            macro SAMPLE address
            ld a,(ASIC_DCSR)      ; 4 us
            and 0x77              ; 2
            ld (address),a        ; 4
            and 7                 ; 2
            or 0x70               ; 2
            ld (ASIC_DCSR),a      ; 4
            ds 46,0
            endm
sample_short:
            SAMPLE TRIAL_REC+0
            SAMPLE TRIAL_REC+1
            SAMPLE TRIAL_REC+2
            SAMPLE TRIAL_REC+3
            ret

; Duration paths sample at the same line rate. Start after L10, then each
; 64 us until DCSR changes from DMA0 enabled. Bound the wait at 1024 lines.
sample_long:
            ld hl,0
.loop:      ld a,(ASIC_DCSR)      ; 4 us
            and 0x77              ; 2
            cp 1                  ; 2
            jr nz,.done           ; 2 if not taken
            inc hl                ; 2
            bit 2,h               ; 2
            jr nz,.timeout        ; 2 if not taken
            ds 45,0
            jp .loop              ; 3
.timeout:   ld hl,0xFFFF
.done:      ld (TRIAL_REC),hl
            ld (TRIAL_REC+2),a
            ret

            ds ISR_CATCH-$,0
            jp sample_ref
handler_end:
            ent

            assert TIMING_A+TIMING_LEN <= ISR_BASE
            assert $ <= RESULTS
