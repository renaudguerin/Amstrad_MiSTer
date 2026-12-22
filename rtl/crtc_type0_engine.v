//============================================================================
//  ACCURACY REFERENCE
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//
//  The counter, sync, and video-pointer behaviour of this module follows The
//  Amstrad CPC CRTC Compendium v1.11, Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual rules
//  cite their ACCC section at the point of implementation.
//============================================================================
//
//  Type-0 CRTC engine (HD6845S / UM6845 as fitted to the CPC classic models),
// active while CRTC_TYPE is low.
//
//  It handles the R0=0 freeze, last line and vertical adjustment, the C0=0
// comparisons, the partial VSYNC hold and display enable. The wrapper decodes
// the CPU bus and owns the shared counters, so a live type change preserves
// them. The engine qualifies writes for its own timing and keeps its private
// state here.

module crtc_type0_engine
(
	input            CLOCK,
	input            CLKEN,
	input            nCLKEN,
	input            nRESET,
	input            CRTC_TYPE,
	input            SNA_LOAD,

	input      [7:0] DI,
	input            r0_write,
	input            r4_write,
	input            r5_write,
	input            r7_write,
	input            r8_write,
	input            r9_write,
	input            r4_data_pending,

	input      [7:0] R0_h_total,
	input      [7:0] R1_h_displayed,
	input      [3:0] R3_h_sync_width,
	input      [3:0] R3_v_sync_width,
	input      [6:0] R4_v_total,
	input      [4:0] R5_v_total_adj,
	input      [6:0] R6_v_displayed,
	input      [6:0] R7_v_sync_pos,
	input      [1:0] R8_skew,
	input      [1:0] R8_interlace,
	input      [4:0] R9_v_max_line,

	input      [7:0] hcc,
	input      [7:0] hcc_next,
	input            hcc_last,
	input      [4:0] line,
	input      [6:0] row,
	input            in_adj,
	input            vsync_mid_phase, // wrapper-selected count phase, including active pulse

	// Wrapper-owned shared counter state read by type-0 rules.
	input            line_last_r,
	input            row_last_r,
	input            frame_adj_r,
	input            row_r6_landing, // any C4 commit reaching stored R6

	// Wrapper-owned VSYNC state read by type-0 rules.
	input            VSYNC_r,
	input            vsync_allow,
	input      [3:0] hsc,

	// Wrapper-owned interlace parity state (ACCC v1.10 ch.19), shared so that
	// a live CRTC_TYPE change preserves it.
	input            parity_frame,
	input            parity_c9,
	input            parity_r6,

	// Counter next-state contributions.
	output           r0_frozen,
	output           hcc_terminal,
	output           line_new,
	output     [4:0] line_next,
	output     [4:0] c5_next,
	output           row_frame_last,
	output     [6:0] row_next,
	output           row_new,
	output           frame_adj,

	// C0<2 comparison values and admission for the wrapper's C0=1 validation.
	output           c0_line_last,
	output           c0_row_last,
	output           c1_last_line_validate,

	// Arbitration route into vertical adjustment on the current CLKEN.
	output           in_adj_route,
	// Deferred single C4 increment while frozen at R0=0 (ACCC v1.10 13.2.6).
	output           frozen_row_advance,
	// Retain the pending adjustment until entry or cancellation.
	output           frame_adj_keep,
	// Widening R0=1 (§13.7.2.2): hold C0=1 on the accepting edge, then take
	// the programmed C4/adjustment step at the next CLKEN.
	output           r0_widen_hold,
	output           r0_widen_step,

	// Video pointer reload / save decisions.
	output           reload,
	output           row_addr_save,

	// Output-stage terms.
	output           field_count_tick,
	output           hsync_off,
	output     [1:0] de_index,
	// Type 0 substitutes a border start when R1>R0 (ACCC v1.10 §17.6.2). The
	// wrapper injects it ahead of the skew delay line.
	output           spurious_border_off,
	output           vsync_line_fire,
	// The type-0 C4=R7 comparison counts only if C0 reached 2 on the
	// preceding line (ACCC §16.4.1.2 p.170). At an ordinary line end the line
	// just finished supplies the result. The half-line path can also derive
	// it from the current line after a snapshot load or type change cleared
	// the history.
	output           vsync_c0_2_qualified,
	output           vsync_line_blocked,
	// IVM VSYNC delay with odd R9 and odd R7 (§19.5.2): suppress holds off
	// the ordinary start during the first line of C4=R7 on an odd
	// ParityFrame. half starts the delayed pulse one line later.
	output           vsync_delay_suppress,
	output           vsync_delay_half,
	output     [3:0] vsc_load,
	output           r7_write_fire,
	output           vsync_holdoff,
	output           vde_toggle,
	output           r6_vder_write,
	output           r6_vder_value,

	// Interlace parity updates and the C9.VMA address (ACCC §19.8.1
	// pp.220-221). The strobes drive the wrapper's shared flops. address_ra
	// drives the RA pins.
	output           pf_write,
	output           pf_value,
	output           pc9_write,
	output           pc9_value,
	output           pr6_write,
	output           pr6_value,
	output           ivm_disp,
	output     [4:0] address_ra
);


// A late R0 write does not cancel a C0=R0 match that was already sampled
// (ACCC §13.6.1 p.124).
// MODEL LIMIT [C0-R0-LATE-WRITE]: the sample is placed at nCLKEN by
// inference. Writes over R0=1 (§13.7.2) and late writes that create a match
// use the live comparison.
reg type0_r0_eq_kept;
wire [7:0] type0_r0_at_sample = r0_write ? DI : R0_h_total;
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || CRTC_TYPE || CLKEN) type0_r0_eq_kept <= 0;
    else if (nCLKEN) type0_r0_eq_kept <= (hcc == type0_r0_at_sample) &&
                                         (type0_r0_at_sample != 8'd1);
end
assign hcc_terminal = hcc_last ||
                      (nRESET && !SNA_LOAD && !CRTC_TYPE && type0_r0_eq_kept);


// Type-0 IVM counting (ACCC §19.8.1 pp.220-221, worked tables pp.222-225, all
// with R9=6).
//
// C9 still counts by 1. The address uses C9.VMA = ((C9 x 2) + ParityC9) mod
// 32. The line-limit test has two independent parts:
//
//   value: C9.VMA on lines that started in IVM (ivm_disp_r), raw C9
//     otherwise. The mode changes "on the next C0=0, after the C9/R9 test of
//     the line" (p.220), so the switch line itself tests raw C9.
//   target: R9 plus one parity bit. That bit is ParityFrame on the entry
//     line, ParityC9 xor R9.0 on steady IVM lines, and 0 on the exit line and
//     after it (exceptions below).
//
// At IVM entry, even R9 seeds ParityC9 from ParityFrame. Odd R9 also includes
// C4.0 on ordinary rows (§19.5.2 pp.206-208). The p.220 update at each row
// end is applied for odd R9 only. It derives ParityC9 from the new C4 and
// ParityFrame, which alternates rows of 5 and 4 lines for R9=7. The frame
// origin resets the odd-R9 seed to the frame parity.
reg        ivm_disp_r; // this line started with IVM active
reg        tog_line; // an R8 toggle write landed during this line
reg        tog_enter_line;

wire r8_write_hit_t0 = !CRTC_TYPE & r8_write;
wire r8_toggle_write_t0 = r8_write_hit_t0 && ((DI[1:0] == 2'b11) != ivm_disp_r);

// C0=0 latches the new line's mode from R8 and consumes the previous line's
// toggle. Both updates are nonblocking, so the comparison on this edge still
// sees the previous line's toggle. A write on this edge affects the next
// line.
// MODEL LIMIT [C0-IVM-FROZEN-TOGGLE]: while R0=0 pins C0, this term is true
// on every CLKEN, so a toggle written during the freeze loses its one-line
// target change. The ACCC does not cover this case.
wire type0_seam = CLKEN && (hcc == 0);

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		ivm_disp_r <= 0;
		tog_line <= 0;
		tog_enter_line <= 0;
	end
	else begin
		if(type0_seam) begin
			ivm_disp_r <= (R8_interlace == 2'b11);
			tog_line <= 0;
		end
		if(r8_toggle_write_t0) begin
			tog_line <= 1;
			tog_enter_line <= (DI[1:0] == 2'b11);
		end
		// MODEL LIMIT [C0-IVM-TOGGLE-PAIR]: R8=3 then R8=0 within one line
		// keeps the entry target for that line. The ACCC does not cover this
		// case. Do not pin it with a test.
	end
end

// IVM entry tests raw C9 on the switch line and C9.VMA afterwards (ACCC
// §19.8.1 pp.220-221). The worked cases there use even R9.
// HARDWARE VERIFIED [C0-IVM-ODD-R9-ENTRY]: writing an odd R9 and then R8=3
// early on the same line holds the row in one field and advances it in the
// other.
// MODEL LIMIT [C0-IVM-ODD-R9-ENTRY]: the trigger is taken to be a changed odd
// R9 followed by IVM entry on the same line. Writes on separate lines, and
// the exact comparison on the first doubled line, are not settled.
reg type0_changed_odd_r9;
reg type0_ivm_paired_entry;
reg type0_ivm_extra_raw_compare;
wire type0_progressive_r9_change = !CRTC_TYPE && r9_write && !ivm_disp_r &&
                                   (R8_interlace == 2'b00) && (DI[4:0] != R9_v_max_line);
// At C0=0 the line has already advanced, even before the CLKEN mode latch, so
// an R8 write there cannot use the previous line's R9 write.
wire type0_ivm_real_entry = r8_toggle_write_t0 && (hcc != 0) &&
                            (R8_interlace == 2'b00) && (DI[1:0] == 2'b11);
wire type0_ivm_extra_raw = type0_ivm_extra_raw_compare && !tog_line;
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || CRTC_TYPE) begin
        type0_changed_odd_r9 <= 0;
        type0_ivm_paired_entry <= 0;
        type0_ivm_extra_raw_compare <= 0;
    end else begin
        // Clear on entry to C0=0. Clearing at the mode latch, at the end of
        // C0=0, would lose an R9 write to the new line.
        if (CLKEN && line_new) type0_changed_odd_r9 <= 0;
        if (type0_seam) begin
            type0_ivm_paired_entry <= 0;
            type0_ivm_extra_raw_compare <= type0_ivm_paired_entry &&
                                           !parity_frame &&
                                           (R8_interlace == 2'b11);
        end
        if (type0_progressive_r9_change) type0_changed_odd_r9 <= DI[0];
        if (type0_ivm_real_entry) type0_ivm_paired_entry <= type0_changed_odd_r9;
        else if (r8_write_hit_t0 && (DI[1:0] != 2'b11)) type0_ivm_paired_entry <= 0;
    end
end

// For odd R9, seed ParityC9 on the first doubled line with C4.0 xor
// ParityFrame (ACCC §19.5.2 pp.206, 208). Even R9 keeps the frame parity
// (§19.8.1 pp.221-223). The switch line still compares with R9 + ParityFrame.
// The new parity takes effect after it, together with IVM.
wire type0_ivm_turn_on = type0_seam && !ivm_disp_r && (R8_interlace == 2'b11);
// MODEL LIMIT [C0-IVM-PARITY-SEED]: the worked example covers ordinary rows.
// Vertical adjustment and the added line keep the frame parity. If C4
// advances on the seed edge during R0=0, the seed uses C4 from before the
// edge.
wire type0_pc9_entry = parity_frame ^
                       (R9_v_max_line[0] && row[0] && !in_adj && !type0_add_line_active);

// With odd R9, every IVM row end sets ParityC9 to the new C4.0 xor
// ParityFrame (p.220). A frame origin uses the new frame's parity (p.207
// table). Even R9 keeps the seeded value.
wire type0_pc9_odd_update = R9_v_max_line[0] && ivm_disp_r &&
                            (pf_write || (row_new && !in_adj));
assign pc9_write = type0_ivm_turn_on || type0_pc9_odd_update;
assign pc9_value = type0_ivm_turn_on ? type0_pc9_entry :
                   pf_write         ? parity_r6 :
                                      (row_next[0] ^ parity_frame);
assign ivm_disp  = ivm_disp_r;
wire [4:0] line_vma = {line[3:0], parity_c9};

// The first fetch of a line that starts in IVM uses its C9.VMA, or raw C9 on
// exit (ACCC §19.8.1 pp.220-221). Choose the address at the line end from the
// R8 value accepted before it, and keep it for the first character. This also
// holds when R0=0 then freezes C0. From the next CLKEN the line's latched
// mode and parity supply the address.
localparam [1:0] ADDRESS_LEGACY = 2'b00, ADDRESS_RAW = 2'b01;
reg [1:0] address_c0_owner;
wire address_entry_in_adj = (row_new && frame_adj) ||
                            (!frame_new_w && (in_adj || in_adj_route));
wire address_entry_parity = (pf_write ? pf_value : parity_frame) ^
    (R9_v_max_line[0] && (row_new ? row_next[0] : row[0]) &&
     !address_entry_in_adj && !(type0_add_line_active && !frame_new_w));
wire address_vma_parity = ivm_disp_r ?
    (pc9_write ? pc9_value : parity_c9) : address_entry_parity;
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || CRTC_TYPE)
        address_c0_owner <= ADDRESS_LEGACY;
    else if (CLKEN && line_new)
        address_c0_owner <= (R8_interlace == 2'b11) ?
                            {1'b1, address_vma_parity} : ADDRESS_RAW;
    else if (type0_seam)
        address_c0_owner <= ADDRESS_LEGACY;
end
assign address_ra = address_c0_owner[1] ? {line[3:0], address_c0_owner[0]} :
                    address_c0_owner == ADDRESS_RAW || !ivm_disp_r ? line : line_vma;

reg        type0_r4_adjust_switch;
reg        type0_r9_live_compare;
reg        type0_r9_at_r0_pending;
reg        type0_r9_early_write_held;
reg        type0_r9_write_seen;
reg        type0_r9_row_step_pending;
wire       type0_r9_row_step_write;
reg        type0_c0_1_adjust;
reg        type0_r0_zero_entry_consumed;
reg        type0_zero_adj_entry;
reg        type0_r5_after_freeze;
reg        type0_r5_adjust_override;
reg  [4:0] type0_r5_adjust_target;
reg        type0_r0_widen_pending;

// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND).
// An R4 write on a last line from C0=2 through C0=R0 switches the line-end
// comparison from C9/R9 to C9/R5, unless R4 stays equal to C4 throughout the
// line (ACCC v1.10 §11.2.2, v1.11 §13.2.1 p.106).
wire       type0_r4_window_write;
wire       type0_r4_switch_write;
wire       type0_r9_compare_write;
wire       type0_r9_pending_r4_cancel = type0_r9_live_compare && in_adj && r4_write &&
                                      (DI[6:0] != row);
wire       type0_r4_switch_active = type0_r4_adjust_switch | type0_r4_switch_write |
                                   type0_r9_pending_r4_cancel;
// When adjustment is already armed, an R9 write keeps C9/R9 selected until
// the pending C4 increment (ACCC §11.2.2 p.83, example 3). An R4 switch has
// priority, even if R4 is restored on the same line (§13.2.1 p.106).
wire       type0_r9_compare_active = (type0_r9_live_compare | type0_r9_compare_write) &
                                   ~type0_r4_switch_active;
// HARDWARE VERIFIED [C0-LAST-LINE-R4]: both opening characters, C0=0 and
// C0=1, sample an R4 write for Last Line (ACCC §12.2 pp.94-95).
// MODEL LIMIT [C0-LAST-LINE-R4]: Last Line can sample R4 data at CLKEN before
// the write is stored, while the adjustment switch (§11.2.2 pp.82-83) sees
// the store. A break at C0=1 can therefore also set the switch at C0=2.
wire       type0_r4_at_c0_write = hcc < 2 &&
                                  (r4_write || (CLKEN && r4_data_pending && !CRTC_TYPE && !in_adj));
wire       type0_c0_1_window = !CRTC_TYPE && hcc == 1 && frame_adj_r && !in_adj;
wire       type0_c0_1_r4_break = type0_c0_1_window && type0_r4_at_c0_write && DI[6:0] != row;
wire       type0_c0_1_r9_change = type0_c0_1_window && r9_write && DI[4:0] != line;
wire       type0_c0_1_break_write = type0_c0_1_r4_break || type0_c0_1_r9_change;
wire       type0_c0_1_adjust_active = type0_c0_1_adjust | type0_c0_1_break_write;
// An R9 write at C0=1 that breaks the match while C4=R4 uses the live C9/R9
// test for this line end and arms the pending C9/R9 phase below (ACCC
// §10.3.1.2 p.76, §13.2.4 p.108; §11.2.2 p.83 example 3 shows the C0=2 case).
wire       type0_c0_1_r9_break = type0_c0_1_r9_change && row == R4_v_total;
// Include the accepting write. With R0=1 this is also the line end, before
// type0_r9_live_compare can latch the pending phase.
wire       type0_c0_1_r9_owner = type0_r9_compare_active ||
    (type0_c0_1_r9_break && !type0_r4_switch_active);
wire       type0_c0_1_r5_owner = type0_c0_1_adjust_active && !type0_c0_1_r9_owner;

// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND).
// Widening R0=1 at C0=1 keeps the row increment of the finished raster, even
// without a frame-end match (ACCC §13.7.2 pp.126-128). Continued adjustment
// depends separately on the armed frame end (§13.7.2.2 p.128).
wire       type0_r0_widen_write_eligible = nRESET && !SNA_LOAD && !CRTC_TYPE &&
									 r0_write && (hcc == 1) &&
									 (R0_h_total == 1) && (DI > 1) &&
									 !in_adj &&
									 (R5_v_total_adj == 0) && (R8_interlace == 0);
wire       type0_r0_widen_write_accept = type0_r0_widen_write_eligible && frame_adj_r;
// A write before CLKEN has already updated R0, so C0 advances 1 to 2 on that
// edge and the pending row step applies there (ACCC §13.7.2 p.127). A write
// accepted on CLKEN itself holds C0=1 for that edge and applies the step on
// the next one.
// MODEL LIMIT [C0-R0-WIDENING]: the ACCC shows the row-only step for an early
// OUT with R5=R8=0 (§13.7.2.1 p.127). It is applied here to every write
// before CLKEN, including a late OUTI. A write on CLKEN itself takes it only
// on an armed frame end.
wire       type0_r0_widen_accept = CLKEN && type0_r0_widen_write_accept;
always @(posedge CLOCK) begin
    if(!nRESET || SNA_LOAD || CRTC_TYPE)
        type0_r0_widen_pending <= 0;
    else if(type0_r0_widen_accept)
        type0_r0_widen_pending <= 1;
    else if(CLKEN)
        type0_r0_widen_pending <= 0;
    else if(type0_r0_widen_write_accept ||
            (type0_r0_widen_write_eligible && line == R9_v_max_line))
        type0_r0_widen_pending <= 1;
end
assign     r0_widen_hold = type0_r0_widen_accept;
assign     r0_widen_step = type0_r0_widen_pending && !SNA_LOAD && !CRTC_TYPE;

// With R0=0 the C0=R0 match holds C0 at 0. It does not produce a stream of
// one-character lines.
wire       r0_frozen_w = hcc_terminal && (hcc == 0);
assign     r0_frozen = !CRTC_TYPE && r0_frozen_w;

wire [4:0] crtc0_line_max = (in_adj ? (R5_v_total_adj - 1'd1) : R9_v_max_line);

// IVM limit target (ACCC §19.8.1 pp.220-225, §19.5.2 pp.206-207). Entry adds
// ParityFrame at once. Steady IVM ends at the first C9.VMA at or above R9.
// The code adds the parity bit: pp.220-221 write "R9 or Parité", but the
// p.207 table for R9=7 ends the even frame at C9.VMA=8, which only the sum
// gives. The sixth bit keeps R9=31 plus one from matching a five-bit raster.
// target = r9 + (toggle ? toggle_addend : line_addend)
function automatic [5:0] ivm_limit_target;
    input [4:0] r9;
    input toggle, toggle_addend, line_addend;
    begin
        ivm_limit_target = {1'b0, r9} + {5'd0, toggle ? toggle_addend : line_addend};
    end
endfunction

wire type0_stored_r9_addend = parity_c9 ^ R9_v_max_line[0];

// Line-end comparison (ACCC §19.8.1 pp.220-225).
// MODEL LIMIT [C0-IVM-ODD-R9-EXIT]: with odd R9 and even ParityC9, the exit
// line uses the target R9+1. The ACCC exit diagrams (pp.221, 224-225) use
// even R9. The rule is limited to ordinary progressive exits. The frame's
// last line keeps its own adjustment and VMA decisions.
wire type0_ivm_exit_odd_limit = nRESET && !SNA_LOAD && ivm_disp_r &&
                               (R8_interlace == 2'b00) && !in_adj && !row_last_r &&
                               R9_v_max_line[0] && !parity_c9;
wire [5:0] type0_limit_target6 = ivm_limit_target(R9_v_max_line, tog_line,
    tog_enter_line ? parity_frame : type0_ivm_exit_odd_limit,
    type0_ivm_extra_raw ? parity_frame : ivm_disp_r ? type0_stored_r9_addend : 1'b0);
// The exit line keeps the C9.VMA test until it ends. The following lines
// compare raw C9 (ACCC §19.8.1 pp.221, 224-225).
wire [4:0] type0_limit_value = ivm_disp_r ? line_vma : line;
// For the paired write, the odd field compares raw C9 with R9 on the switch
// line. The even field does so on the first IVM line instead. The C0=1 Last
// Line comparison keeps its ordinary IVM value.
wire [4:0] type0_live_limit_value = type0_ivm_extra_raw ? line : type0_limit_value;
wire       type0_ivm_limit = type0_ivm_paired_entry ?
                             (parity_frame && (line == R9_v_max_line)) :
                             ({1'b0, type0_live_limit_value} == type0_limit_target6);

wire       type0_r5_write = !CRTC_TYPE && r5_write;
wire [4:0] type0_effective_r5 = type0_r5_write ? DI[4:0] : R5_v_total_adj;
wire       type0_r5_early_write = type0_r5_write && hcc <= 2;
wire       type0_r5_window_write = type0_r5_early_write &&
                                  (in_adj || type0_c0_1_r5_owner);
wire       type0_zero_adj_entry_active = type0_zero_adj_entry &
                                         ~(type0_r5_early_write && (|DI[4:0]));
// Both targets are compared in parallel with the R4/R9 arbitration. The saved
// target is R5-1. Live R5 compares with C9+1 modulo 32. An early write
// supplies live R5 even when it replaces a saved target.
wire       type0_r5_use_saved = type0_r5_adjust_override && !type0_r5_early_write;
// Five bits, so that R5=0 matches C9=31 through the wrap.
wire [4:0] type0_line_next_raw = line + 5'd1;
wire       type0_r5_live_match = type0_line_next_raw == type0_effective_r5;
wire       type0_r5_adjust_match = type0_r5_use_saved ?
                                   (line == type0_r5_adjust_target) : type0_r5_live_match;
// The next three wires are valid only while in_adj is set or
// c0_1_adjust_active is clear. Outside in_adj, only type0_c0_1_r5_owner could
// reach the saved target, and the c0_1_adjust_active branch below consumes it
// first. Do not read them in a new C0=1 context.
wire       type0_r5_limit_match = in_adj ? type0_r5_adjust_match : type0_r5_live_match;
wire       type0_r5_zero = (in_adj && type0_r5_use_saved) ?
                           (&type0_r5_adjust_target) : !(|type0_effective_r5);
wire       type0_r5_override_active = in_adj && (type0_r5_adjust_override || type0_r5_early_write);
wire       type0_r9_at_r0_write;
wire       type0_r9_at_r0_active = type0_r9_at_r0_pending | type0_r9_at_r0_write;
// When Last Line is false, the line end uses the live C9/R9 comparison, not
// the value latched at C0=0 (§10.3.1.1). R9=0 written after C0=1 therefore
// increments C4 on the next line, as in the §12.2.1 example. type0_ivm_limit
// also covers IVM lines and R8 toggles (§19.8.1). With IVM off it is C9=R9.
wire       type0_live_line_last = type0_ivm_limit;
wire       type0_last_line_armed = line_last_r & row_last_r;
// With R0=1, C0=1 is also the line end, so use the C0=1 validation on that
// edge, before the wrapper's latches update. An R4 break has already selected
// R5 for this additional line, and its next C9 can reach the target at the
// first line end (ACCC §12.2 p.95, §11.2.2 p.83, §13.2.4 p.108). A pending R9
// comparison excludes this path.
wire       type0_c0_1_r5_end = type0_c0_1_r5_owner && type0_r5_adjust_match;
// While C4=R4 is pending, R9 still controls the first forced additional line,
// and an R9 value restored before R0 can match at this line end (ACCC §11.2.2
// p.83, §13.2.4 p.108). The accepting C0=1 edge and an R9 write at C0=R0 have
// their own priorities.
wire       type0_c0_1_r9_match = type0_c0_1_adjust && type0_c0_1_r9_owner &&
                               !type0_r9_at_r0_active && type0_live_line_last;
// After a live R0=0 entry, a stored R5 write can end the adjustment on this
// line. An end already latched at C0, and the added interlace line, keep
// priority.
wire       type0_frozen_r5_match = in_adj && type0_r5_after_freeze &&
                                 !type0_add_line_active && (line == crtc0_line_max);
wire       type0_selected_rollover_line_last = type0_c0_1_adjust_active ?
                                     (type0_c0_1_r5_end | type0_c0_1_r9_match) :
                                     c1_last_line_validate ? 1'b1 :
                                     (type0_r9_at_r0_active || type0_r4_switch_active) ?
                                         type0_r5_limit_match :
                                     type0_r9_compare_active ? type0_live_line_last :
                                     type0_r5_override_active ?
                                         (type0_r5_limit_match | type0_zero_adj_entry_active) :
                                     (in_adj | type0_last_line_armed) ?
                                         (line_last_r | type0_frozen_r5_match) :
                                         type0_live_line_last;
// During ordinary adjustment, C4=R4 lets C9=R9 advance C4 and reset C9 again.
// R5 still ends the adjustment, also when the calculated C9 is 0 and R5=0
// (ACCC §11.2.2 pp.82-83, §13.2.4 p.108).
// HARDWARE VERIFIED [C0-ADJ-R4-REMATCH]: restoring R4 on the previous or on
// the matching line re-enables this row end. Restoring it after C9 has passed
// R9 does not.
// MODEL LIMIT [C0-ADJ-R4-REMATCH]: equality is taken live at the line end. An
// earlier sample on the same line, after the write, would fit as well. The
// rule is off on a line where an R9 write at C0=R0 selected the comparison,
// because its C4 step comes from the latched Last Line and could then differ
// from the C9 reset. It is also off during IVM or an R8 toggle, where the
// ParityC9 row-end update (§19.8.1 p.220) is defined only for ordinary rows.
wire       type0_adj_r9_rollover = in_adj && !type0_c0_1_adjust_active &&
                                  !type0_r9_at_r0_active &&
                                  !ivm_disp_r && !tog_line &&
                                  !type0_r4_switch_active &&
                                  !type0_r9_compare_active &&
                                  (row == R4_v_total) && type0_live_line_last &&
                                  !type0_selected_rollover_line_last;
wire       type0_adj_r9_zero_end = type0_adj_r9_rollover && type0_r5_zero;
wire       type0_rollover_line_last = type0_selected_rollover_line_last |
                                     type0_adj_r9_rollover;
// In the pending C4=R4 phase, the C9 reset already calculates the next line.
// If that 0 reaches an R5=0 target, adjustment ends without an extra
// C4=R4+1/C9=0 line (ACCC §11.2.2 pp.82-83, §13.2.4 p.108).
wire       type0_r9_zero_adjust_end = (in_adj | type0_c0_1_r9_match) &&
                                     type0_r9_compare_active &&
                                     type0_rollover_line_last && type0_r5_zero;
// R5 can enable adjustment through C0=2. Later, R5=0 cancels ordinary entry
// and a positive rewrite cannot arm it again (ACCC §13.2.1 p.106). The same
// decision applies at the line end (§11.2.2 pp.82-83) and on each earlier
// character.
// HARDWARE VERIFIED [C0-ADJ-R5-CANCEL]: clearing R5 after C0=2 cancels
// adjustment even when R5 is restored nine characters later.
// MODEL LIMIT [C0-ADJ-R5-CANCEL]: sampling once per character is inferred.
// Forced entry and switched R4/R9 comparisons keep their own C9 rules.
wire       type0_ordinary_entry = hcc > 2 && frame_adj_r && !in_adj &&
                                  type0_last_line_armed && !type0_c0_1_adjust_active &&
                                  !type0_r4_switch_active && !type0_r9_compare_active &&
                                  !type0_r9_at_r0_active;
assign frame_adj_keep = !(hcc == 2 || type0_ordinary_entry) || |type0_effective_r5;

// Use the same decision when the line ends on this edge, before frame_adj_r
// updates. A forced C0=1 entry has its own comparison even with R5=0.
wire       type0_adjustment_selected = type0_c0_1_adjust || (frame_adj_r && frame_adj_keep);
wire       type0_forced_adjust_end = type0_r9_zero_adjust_end | type0_c0_1_r5_end;
// An unequal R4 selects C9/R5 (ACCC §11.2.2 p.83).
// HARDWARE VERIFIED [C0-R9-TERMINAL-R4]: a terminal R9 write holds C4 while R4
// is unequal. Restoring R4 earlier on the line lets C4 advance.
// MODEL LIMIT [C0-R9-TERMINAL-R4]: an R4 write on the same line end, and the
// interaction with IVM, are not measured.
wire       type0_r9_use_latched_row_step = type0_r9_at_r0_active &&
                                         (!type0_r4_adjust_switch || row == R4_v_total);
// A snapshot load has priority over a data write on the same edge and cancels
// the pending observation.
wire       type0_r9_row_step = type0_r9_row_step_write |
                               (nRESET && !SNA_LOAD && type0_r9_row_step_pending);
wire       type0_rollover_row_last = type0_r9_use_latched_row_step ? line_last_r :
                                     type0_rollover_line_last | type0_r9_row_step;

assign line_new = hcc_terminal && !r0_frozen_w && !type0_r0_widen_accept;
// On the intercept edge the line that starts is the additional one, and its
// C9 continues the adjustment count to R5 (ACCC §11.2 p.85). Use 0 when a
// write on this edge clears R5 and the R9 match has calculated C9=0 (§11.2.2
// p.82). A zero target saved at C0<=2 can coexist with a later positive
// stored R5.
wire       type0_add_line_write_zero = type0_r5_write && !(|DI[4:0]) &&
                                      (type0_ordinary_entry || type0_r9_zero_adjust_end ||
                                       type0_adj_r9_zero_end);
wire [4:0] type0_add_line_c9 = type0_add_line_write_zero ?
                              5'd0 : R5_v_total_adj;
assign line_next = type0_add_intercept ? type0_add_line_c9 :
                   (type0_rollover_line_last && !type0_r9_row_step_write) ?
                   5'd0 : line + 5'd1;
assign c5_next = 5'd0;

// Adjustment blocks the frame reset even when an R4 rematch advances the row.
// While R9 is compared, only type0_r9_zero_adjust_end can end adjustment. A
// forced R5 end requires R5 to be the selected comparison (ACCC §11.2.2
// pp.82-83, §13.2.4 p.108).
wire       type0_adjust_blocks_origin = (type0_adjustment_selected | type0_r9_compare_active) &
                                        ~type0_forced_adjust_end;

// A frame reset needs the combined Last Line decision. C4=R4 alone cannot
// reset the frame after an early R9 write cancelled it (ACCC §10.3.1.2 p.77,
// §12.2 pp.94-95).
wire       crtc0_row_frame_last = (type0_last_line_armed | in_adj) &
                                  ~type0_adjust_blocks_origin &
                                  (~type0_adj_r9_rollover | type0_adj_r9_zero_end);
// Additional interlace line (ACCC §19.6.1 p.217). With R8=1 or 3 and ParityR6
// odd, one line follows the R5 lines, or the last row when R5=0, before the
// frame origin. ParityR6 is captured when C4 reaches R6. If C4 cannot reach
// R6, it stays frozen and the line appears every frame or never (§19.5.2
// p.206).
// C4 increments once for the whole additional period, so it stays at R4+1,
// and C9 continues at R5: "the counting is done as if this line had been
// added to R5" (§11.2 p.85). The frame origin moves to the end of this line,
// whose duration counts in the following odd frame (§19.3 p.200).
wire       type0_add_armed = R8_interlace[0] && parity_r6;
reg        type0_add_line_active;
wire       type0_frame_end_raw = row_new & crtc0_row_frame_last;
wire       type0_add_intercept = type0_frame_end_raw && !type0_add_line_active &&
								 type0_add_armed;
assign     frame_adj = type0_adjust_blocks_origin | c1_last_line_validate | type0_add_intercept;
assign     row_frame_last = crtc0_row_frame_last & ~type0_add_intercept;
// MODEL LIMIT [C0-ADDED-LINE-REMATCH]: when an R9 match during adjustment
// ends into the additional line, C4 is held as for an ordinary additional
// line (§19.6.1 p.217).
assign     row_next = type0_add_intercept ? (in_adj ? row : row + 7'd1) :
									 row_frame_last ? 7'd0 : row + 1'd1;
assign     row_new = line_new & type0_rollover_row_last;
wire       frame_new_w = row_new & row_frame_last;

// Type-0 parity (ACCC §19.5.2 p.206). ParityFrame takes ParityR6 at the frame
// origin. ParityR6 captures the inverse of ParityFrame when C4 reaches R6,
// whatever R8 holds. The frame origin itself is excluded. A row-only carry
// also counts, although the wrapper leaves display enable unchanged there.
// The frame-end toggle in the p.220 pseudocode is equivalent to this copy at
// the origin.
assign pf_write  = frame_new_w;
assign pf_value  = parity_r6;
// A rematch that advances C4 (§13.2.4 p.108) can reach R6 and capture
// ParityR6. One that ends into the additional line holds C4 and cannot.
// MODEL LIMIT [C0-R6-ADJ-PARITY]: other adjustment rows do not capture
// ParityR6. Only the rematch is an exception.
wire       type0_adj_r9_row_step = row_new && type0_adj_r9_rollover &&
                                  !type0_add_intercept;
// Valid only while Type 0 is selected: row_r6_landing follows the wrapper's
// muxed row, while frame_new_w and the adjustment terms belong to this
// engine.
assign pr6_write = row_r6_landing && !frame_new_w &&
                   (!in_adj || type0_adj_r9_row_step);
assign pr6_value = parity_frame ^ 1'd1;

wire       type0_r9_at_c0_write = r9_write && hcc < 2;
wire       type0_r5_at_c0_write = type0_r5_write && hcc == 0;
wire [6:0] type0_c0_r4 = type0_r4_at_c0_write ? DI[6:0] : R4_v_total;
// CRTC 0 evaluates C9=R9 and C4=R4 at C0<2 with the updated value when R4 or
// R9 is written there (ACCC §12.2 pp.94-95). CRTC 2 differs: R9 arrives too
// late for C0=0 (§12.4.1 p.97).
wire [4:0] type0_c0_r9 = type0_r9_at_c0_write ? DI[4:0] : R9_v_max_line;
wire [4:0] type0_c0_r5 = type0_r5_at_c0_write ? DI[4:0] : R5_v_total_adj;
wire [4:0] type0_c0_adjust_line_max = (type0_c0_r5 - 1'd1);
wire       type0_c0_zero_adj_entry = type0_zero_adj_entry & ~(type0_r5_at_c0_write & (|DI[4:0]));
// C0=0 uses the incoming line's R8 mode and the pending toggle (ACCC §12.2
// pp.94-95, §19.8.1 pp.220-221). A new R9 enters the sum, but the parity
// adjustment uses the stored R9.0.
// MODEL LIMIT [C0-IVM-SEAM-R9]: using the stored R9.0 here, while C0=1 uses
// the new one, is not backed by a measurement.
wire       type0_seam_ivm = (R8_interlace == 2'b11);
wire [4:0] type0_seam_value = type0_seam_ivm ? line_vma : line;
wire [5:0] type0_seam_target6 = ivm_limit_target(type0_c0_r9, tog_line,
    tog_enter_line ? parity_frame : 1'b0, type0_seam_ivm ? type0_stored_r9_addend : 1'b0);
wire       type0_c0_row_last = (row == type0_c0_r4);
// On the additional line (C9=R5) latch the row end here so that the line ends
// at the frame origin. The adjustment limit (R5-1) cannot match.
wire       type0_c0_line_last = (in_adj && !type0_r9_compare_active) ? (((type0_add_line_active && (line == type0_c0_r5)) |
											(line == type0_c0_adjust_line_max)) | type0_c0_zero_adj_entry) :
										(({1'b0, type0_seam_value} == type0_seam_target6));
assign     c0_line_last = type0_c0_line_last;
assign     c0_row_last = type0_c0_row_last;
// A false Last Line can become true at C0=1 as well as at C0=0 (ACCC §12.2
// pp.94-95). A break at C0=1 has already entered adjustment, so a restoring
// write must not count as a new last line. Active adjustment keeps its own
// count.
// An R8 write changes the IVM value only after this line's comparison
// (§19.8.1 p.220), so C0=1 uses the current line's value. The target parity
// changes at once, and in steady IVM it follows the new R9 (§19.5.2 p.207).
wire       type0_c1_toggle = tog_line || r8_toggle_write_t0;
wire       type0_c1_enter = r8_toggle_write_t0 ? (DI[1:0] == 2'b11) : tog_enter_line;
wire [5:0] type0_c1_limit_target = ivm_limit_target(type0_c0_r9, type0_c1_toggle,
    type0_c1_enter ? parity_frame : 1'b0, ivm_disp_r ? (parity_c9 ^ type0_c0_r9[0]) : 1'b0);
wire       type0_c1_line_last = ({1'b0, type0_limit_value} == type0_c1_limit_target);
assign     c1_last_line_validate = !CRTC_TYPE && (hcc == 1) && !in_adj &&
                                  !type0_c0_1_adjust_active &&
                                  type0_c1_line_last && type0_c0_row_last;

// R4/R9 writes select the comparison before the line-end decision above. Only
// at C0=2 is admission still open. Neither write can change R5, so use the
// stored R5 and avoid a loop through frame_adj_keep.
wire       type0_adjustment_r4r9 = type0_c0_1_adjust ||
                                   (frame_adj_r && (hcc != 2 || |R5_v_total_adj));
assign type0_r4_window_write = !CRTC_TYPE && r4_write &&
								  hcc >= 2 && hcc <= R0_h_total &&
								  type0_adjustment_r4r9 && !in_adj;
assign type0_r4_switch_write = type0_r4_window_write && DI[6:0] != row;
// One R9 write from C0=2 on, outside adjustment, classified once by its
// position relative to R0. A write through R0-1 keeps C9/R9 pending, and one
// at R0 does not (ACCC §11.2.2 p.83). When adjustment is not selected, only
// the terminal case below applies.
wire       type0_r9_line_write = !CRTC_TYPE && r9_write &&
                                 hcc >= 2 && !in_adj;
wire       type0_r9_pre_terminal_write = type0_r9_line_write && hcc < R0_h_total;
wire       type0_r9_terminal_write = type0_r9_line_write && hcc_last;
assign type0_r9_compare_write = type0_r9_pre_terminal_write && type0_adjustment_r4r9;
// A strobe that started in the earlier window keeps that classification. One
// that began outside it is classified at R0.
assign type0_r9_at_r0_write = type0_r9_terminal_write && type0_adjustment_r4r9 &&
                              !type0_r9_early_write_held;
// On an ordinary line whose C9/R9 already matched, an R9 write on the last
// character keeps the C4 step even though the new R9 makes C9 increment (ACCC
// §10.3.1.2 pp.76-77). Last Line keeps its own frame reset (§12.2 pp.94-95).
// Only the first clock of the write counts.
// MODEL LIMIT [C0-R9-TERMINAL-STEP]: the rule is limited to progressive mode
// with R5=0, the only case with evidence.
assign type0_r9_row_step_write = nRESET && !SNA_LOAD && type0_r9_terminal_write &&
                                 !type0_adjustment_r4r9 && !type0_r9_write_seen &&
                                 !type0_last_line_armed && !ivm_disp_r && !tog_line &&
                                 (R8_interlace == 2'd0) && (R5_v_total_adj == 5'd0) &&
                                 line_last_r && (line == R9_v_max_line) &&
                                 (DI[4:0] != line);

// A forced line end uses up the short-line exception even when the adjustment
// ends on the same edge.
wire type0_forced_adjust_line_end = line_new && (type0_r4_switch_active |
                                                type0_r9_compare_active |
                                                type0_c0_1_adjust_active);
assign in_adj_route = !CRTC_TYPE && !type0_forced_adjust_end && type0_forced_adjust_line_end;

// On the first repeated C0=0, C9 freezes but a C9/R9 match still consumes the
// pending C4 increment once. A simultaneous C4/R4 match enters the short-R0
// default adjustment (ACCC v1.10 §11.2.2, §13.2.1, §13.2.6).
assign frozen_row_advance = !CRTC_TYPE && r0_frozen && !in_adj &&
	!type0_r0_zero_entry_consumed && line == R9_v_max_line;

assign reload = ~CRTC_TYPE & frame_new_w;
assign row_addr_save = hcc == R1_h_displayed && type0_live_line_last;

// Additional-line state: set where the frame origin would have been and
// cleared by the true origin that ends the line. The set term comes first
// because the intercept masks frame_new_w on that edge. Both terms stay high
// for a whole character, so the flop must be gated with CLKEN or it would
// toggle on every clock.
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) type0_add_line_active <= 0;
	else if(CLKEN && type0_add_intercept) type0_add_line_active <= 1;
	else if(CLKEN && frame_new_w) type0_add_line_active <= 0;
end

// Register writes arrive between CLKENs. Keep the selected comparison for the
// rest of the line.
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		type0_r4_adjust_switch <= 0;
		type0_r9_live_compare <= 0;
		type0_r9_at_r0_pending <= 0;
		type0_r9_early_write_held <= 0;
		type0_r9_write_seen <= 0;
		type0_r9_row_step_pending <= 0;
		type0_c0_1_adjust <= 0;
		type0_r0_zero_entry_consumed <= 0;
		type0_zero_adj_entry <= 0;
		type0_r5_after_freeze <= 0;
		type0_r5_adjust_override <= 0;
		type0_r5_adjust_target <= 0;
	end
	else begin
		// Ordinary adjustment requires R4 to stay equal to C4 throughout the
		// line (ACCC §13.2.1 p.106). An unequal R4 write from C0=2 to C0=R0
		// sets this flag for the rest of the line. A later equal write must
		// not clear it.
		if(CLKEN && line_new) type0_r4_adjust_switch <= 0;
		else if(type0_r4_switch_write || type0_r9_pending_r4_cancel)
			type0_r4_adjust_switch <= 1;
		if(type0_r4_switch_active) type0_r9_live_compare <= 0;
		// An R9 break at C0=1 enters adjustment on this line and keeps C9/R9
		// while C4=R4 (ACCC §12.2 p.95, §11.2.2 p.83 example 3, §13.2.4
		// p.108). An R4 break selects R5 instead, and later R9 writes cannot
		// start a pending phase.
		else if(type0_c0_1_r9_break ||
				(type0_r9_compare_write && !type0_c0_1_adjust_active))
			type0_r9_live_compare <= 1;
		// C4 advancing ends the pending R9 comparison, also when a restored
		// match occurs on the first line end. The unequal R4 write above
		// selects R5 even if R4 is restored later.
		else if(CLKEN && row_new) type0_r9_live_compare <= 0;
		// MODEL LIMIT [C0-R9-WRITE-SPAN]: one OUT can span the characters
		// R0-1 and R0, which the ACCC treats differently (§11.2.2 p.83). The
		// write keeps its earlier classification until the strobe ends. The
		// exact instant is not measured.
		type0_r9_write_seen <= r9_write;
		if(CLKEN && line_new) type0_r9_row_step_pending <= 0;
		else if(type0_r9_row_step_write) type0_r9_row_step_pending <= 1;
		if(!r9_write) type0_r9_early_write_held <= 0;
		else if(type0_r9_compare_write) type0_r9_early_write_held <= 1;
		if(type0_r9_at_r0_write) type0_r9_at_r0_pending <= 1;
		else if(CLKEN && line_new) type0_r9_at_r0_pending <= 0;
		// A line end consumes the override. A write accepted on that edge
		// still acts through type0_effective_r5, but must not reach the next
		// line's state.
		if(CLKEN && line_new) begin
			type0_r5_adjust_override <= 0;
			type0_r5_adjust_target <= 0;
		end
		// Keep the R5 target selected for the forced line through late
		// writes. Writes at C0<=2 below can still replace it. With a short
		// R0, the line_new branch above has already consumed it.
		else if(type0_c0_1_r4_break) begin
			type0_r5_adjust_override <= 1;
			type0_r5_adjust_target <= R5_v_total_adj - 5'd1;
		end
		else if(type0_r5_window_write) begin
			type0_r5_adjust_override <= 1;
			type0_r5_adjust_target <= DI[4:0] - 1'd1;
		end
		// With R0=1 a C0=1 write is also the line end. Its effect is consumed
		// on that edge and must not reach the next line.
		if(CLKEN && line_new) type0_c0_1_adjust <= 0;
		else if(type0_c0_1_break_write) type0_c0_1_adjust <= 1;
		if(!r0_frozen_w) type0_r0_zero_entry_consumed <= 0;
		else if(CLKEN) type0_r0_zero_entry_consumed <= 1;
		if(type0_r5_write && (hcc <= 2) && (|DI[4:0])) type0_zero_adj_entry <= 0;

		if(CLKEN) begin
			// After an R0=0 freeze, the calculated C9 is compared with R5
			// (ACCC §13.2.6 p.110).
			// MODEL LIMIT [C0-FREEZE-R5]: a stored late R5 write takes part
			// in that comparison. How late a write may arrive is not
			// measured.
			if(frame_new_w) type0_r5_after_freeze <= 0;
			else if(frozen_row_advance && row == R4_v_total)
				type0_r5_after_freeze <= 1;

			if(type0_forced_adjust_line_end)
				// Forced C0=1 entry counts the calculated C9 to R5 (ACCC
				// §12.2 p.95, §13.2.4 p.108). The one-extra-line flag below
				// belongs only to an unmodified short-R0 entry (§13.2.1
				// p.106).
				type0_zero_adj_entry <= 0;
			// After an R0=0 freeze, adjustment resumes with C9+1 compared to
			// R5 (ACCC §13.2.6 p.110). Its entry uses the frozen C4 increment
			// and does not qualify for this short-line case, which belongs to
			// a completed R0=1 line (§13.2.5).
			else if(row_new) begin
				if(frame_adj)
					type0_zero_adj_entry <= !(|type0_effective_r5);
				else if(frame_new_w)
					type0_zero_adj_entry <= 0;
			end
		end
	end
end

// Partial first line of a VSYNC started by an R7=C4 write after C0=1. The
// count tick that ends it must not use up the first C3h unit (ACCC v1.10
// §14.2, §16.4.1). Cleared on a snapshot load and while another type is
// selected.
reg        type0_vsync_wait_line_start;

// C0 must actually reach 2 on the line before C4=R7 (ACCC §16.4.1.2 p.170,
// confirmed by Longshot on 2026-08-31).
// This is line history, not a test of the current R0: changing R0 from above
// 2 to 0 or 1 at C0=0 of the target line still starts VSYNC.
reg type0_vsync_c0_2_seen;
reg type0_vsync_preceding_c0_2;
// The live value also rebuilds the history after a clear: if C0 is already
// past 2, this line has passed C0=2.
wire type0_vsync_line_reached_c0_2 = type0_vsync_c0_2_seen || (hcc >= 8'd2);
wire type0_vsync_field_c0_2 = type0_vsync_preceding_c0_2 ||
								 type0_vsync_line_reached_c0_2;
assign vsync_c0_2_qualified = vsync_mid_phase ? type0_vsync_field_c0_2 :
									 type0_vsync_line_reached_c0_2;

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		type0_vsync_c0_2_seen <= 0;
		type0_vsync_preceding_c0_2 <= 0;
	end
	else if(CLKEN) begin
		if(line_new) begin
			type0_vsync_preceding_c0_2 <= type0_vsync_line_reached_c0_2;
			type0_vsync_c0_2_seen <= 0;
		end
		else if(hcc == 8'd2) begin
			type0_vsync_c0_2_seen <= 1;
		end
	end
end

wire vsync_count_tick_t0 = CLKEN &&
	(vsync_mid_phase ? (!r0_frozen_w && (hcc_next == {1'b0, R0_h_total[7:1]})) : line_new);

assign field_count_tick = !r0_frozen_w && (hcc_next == {1'b0, R0_h_total[7:1]});

// On a row's last line, the R7 comparison at C0=R0 already concerns the next
// row (ACCC §16.4 p.170). Writing the current C4 there is therefore the next
// row's C0<2 case, which is blocked (§16.4.1.1 p.170).
// MODEL LIMIT [C0-R7-ROW-END]: blocking the pulse is inferred from a
// measurement, not stated on p.170. If the next row keeps the same C4 (R4=0
// or a held row), the match stands and VSYNC starts at once.
// The test uses this engine's C4 commit (row_new), so held adjustment lines
// and IVM row ends follow the counters.
wire r7_write_row_end_t0 = (hcc == R0_h_total) && row_new && (row_next != row);
wire r7_write_fire_t0 = !VSYNC_r && vsync_allow && (hcc > 1) && !r7_write_row_end_t0;
assign r7_write_fire = r7_write_fire_t0;
assign vsync_holdoff = !CRTC_TYPE && type0_vsync_wait_line_start;

always @(posedge CLOCK) begin
	if(~nRESET) begin
		type0_vsync_wait_line_start <= 0;
	end
	else begin
		if(vsync_count_tick_t0) begin
			if(!CRTC_TYPE && type0_vsync_wait_line_start)
				type0_vsync_wait_line_start <= 0;
		end
		if(r7_write) begin
			if(row != DI[6:0]) begin
				// A false comparison only re-arms. It leaves the hold
				// unchanged.
			end
			else if(r7_write_fire_t0)
				type0_vsync_wait_line_start <= !vsync_count_tick_t0;
			else if(!VSYNC_r) begin
				type0_vsync_wait_line_start <= 0;
			end
		end
		if(CRTC_TYPE || SNA_LOAD) type0_vsync_wait_line_start <= 0;
	end
end

// With R6=0, display alternates between border and display within each
// character of the frame's first line (ACCC v1.10 §21.3).
assign vde_toggle = !CRTC_TYPE && row == 0 && line == 0 && R6_v_displayed == 0;

// IVM VSYNC delay (ACCC §19.5.2 pp.206-207). With odd R9 and odd R7, a frame
// with odd ParityFrame starts VSYNC one line later, on the second line of
// C4=R7 where C9.VMA=2. Both frames then start it at the same physical line.
// Even R7 needs no correction.
//  d1: set where the ordinary start was due. It suppresses that start for the
//      first line of C4=R7 and starts the pulse at the end of that line.
//  d2: the half-line event one line later, needed when R8 leaves IVM. In
//      steady IVM the pulse starts from d1.
// Use the committed row (row_new), because an R4 write that selects C9/R5
// holds C4 even while C9/R9 matches (§11.2.2 p.83 example 2). VSYNC starts
// when C4 reaches R7 (§16.4.1 p.170).
wire       vsync_fire_seam_raw = row_new && (row_next == R7_v_sync_pos);
wire       vsync_fire_seam = vsync_fire_seam_raw && type0_vsync_line_reached_c0_2;
// In progressive mode a blocked comparison is consumed on row entry. In
// interlace it is consumed at the half-line count point, from stored history
// or from C0=2 seen on the current line.
assign vsync_line_blocked = vsync_mid_phase ?
	((row == R7_v_sync_pos) && (line == 0) && !type0_vsync_field_c0_2) :
	(vsync_fire_seam_raw && !type0_vsync_line_reached_c0_2);
wire       type0_vsync_delay_arm = R9_v_max_line[0] && ivm_disp_r &&
                                   R7_v_sync_pos[0] && parity_frame && !in_adj;
reg        type0_vsync_delay_d1;
reg        type0_vsync_delay_d2;
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | CRTC_TYPE) begin
		type0_vsync_delay_d1 <= 0;
		type0_vsync_delay_d2 <= 0;
	end
	else if(CLKEN && hcc_terminal && !type0_r0_widen_accept) begin
		type0_vsync_delay_d1 <= vsync_fire_seam && type0_vsync_delay_arm;
		type0_vsync_delay_d2 <= type0_vsync_delay_d1;
	end
end
assign vsync_line_fire = (vsync_fire_seam && !type0_vsync_delay_arm) ||
                         type0_vsync_delay_d1;
// Qualify both delay outputs with the type. d1/d2 clear one clock after a
// switch to type 1, and the wrapper samples them on that clock, so a stale
// suppress would cancel a type-1 VSYNC start.
assign vsync_delay_suppress = !CRTC_TYPE && type0_vsync_delay_d1;
assign vsync_delay_half = !CRTC_TYPE && type0_vsync_delay_d2;
assign vsc_load = R3_v_sync_width - 1'd1;

assign hsync_off = (hsc == R3_h_sync_width);
assign de_index = R8_skew;

// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND).
// When R1>R0, C0=R1 never occurs, so type 0 starts the border at C0=R0
// instead (ACCC §17.6.2 p.188). The wrapper narrows it to the second 0.5 us
// with nCLKEN. A programmed skew counts from this substituted event, and skew
// 3 suppresses it (§19.2.4 p.196).
// The term is combinational because the C0=R1 comparison is live (§17.3) and
// must follow R0/R1 writes. Type 1 shows no border byte here (pp.188-189,
// §28.1.6). With R0=0 the half-character gate gives the alternating display
// and border bytes of p.188.
assign spurious_border_off = !CRTC_TYPE &&
							 (R1_h_displayed > R0_h_total) &&
							 (hcc == R0_h_total);

// An R6 write that equals C4 clears vde_r, except on the first line of the
// frame.
assign r6_vder_write = (row == DI[6:0]) && !(row == 0 && line == 0);
assign r6_vder_value = 1'b0;

endmodule
