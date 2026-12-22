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
// Type-1 CRTC engine (UM6845R behaviour), active while CRTC_TYPE is high.
//
// It handles C5 adjustment, C4/C9 line ends, address reloads on rows 0 and 1,
// the fixed 16-line VSYNC, zero-width HSYNC, R6 display writes and status bit
// 5. The wrapper decodes the CPU bus and owns the shared counters, so a live
// type change preserves them. The engine qualifies writes for its own timing
// and keeps its private state here.

module crtc_type1_engine
(
	input            CLOCK,
	input            CLKEN,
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
	input            r6_latch_write,

	input      [7:0] R0_h_total,
	input      [7:0] R1_h_displayed,
	input      [3:0] R3_h_sync_width,
	input      [6:0] R4_v_total,
	input      [4:0] R5_v_total_adj,
	input      [6:0] R6_v_displayed,
	input      [6:0] R7_v_sync_pos,
	input      [1:0] R8_interlace,
	input      [4:0] R9_v_max_line,

	input      [7:0] hcc,
	input      [7:0] hcc_next,
	input            hcc_last,
	input            hcc_end,
	input      [4:0] line,
	input      [6:0] row,
	input      [4:0] c5,
	input            in_adj,
	input            crtc1_adj_from_row0,

	// Wrapper-owned VSYNC/display state read by type-1 rules.
	input            VSYNC_r,
	input            vsync_allow,
	input      [3:0] hsc,
	input            vde_r,

	// Wrapper-owned interlace parity state (ACCC v1.10 ch.19), shared so that
	// a live CRTC_TYPE change preserves it. The engine returns the type-1
	// updates.
	input            parity_frame,
	input            parity_c9,
	// Shared mid-line VSYNC phase, including a parity change on this edge.
	input            vsync_mid,

	// Counter next-state contributions.
	output           line_last,
	output           line_new,
	output     [4:0] line_next,
	output reg [4:0] c5_next,
	output           row_last,
	output           row_frame_last,
	output     [6:0] row_next,
	output           row_new,
	output           frame_adj,
	output           adj_from_row0,

	// Video pointer reload / save decisions.
	output           reload,
	// The row-0 part of reload alone: the frame origin and every line end
	// within row 0 except its last (§20.3.2). The wrapper loads it from
	// R12/R13 as they stand after the edge, so a write on that edge is taken.
	output           row0_reload,
	output           row_addr_save,

	// Output-stage terms.
	output           field_count_tick,
	output           hsync_off,
	output     [1:0] de_index,
	output           vsync_line_fire,
	output     [3:0] vsc_load,
	output           r7_write_fire,
	output           r7_write_defer,
	output           r7_mid_fire,
	output           r6_vde_value,
	output           r6_write_match,

	// A write that widens R0 on C0=R0 asks the wrapper, which owns C0, to
	// defer this line end (§13.7.1.2). The deferred line end returns as
	// hcc_end.
	output           rfd_r0_extend,

	// Interlace parity updates (ACCC v1.10 §19.5.3, §19.8.2). pf_write and
	// pc9_write store a value in the shared flops on this edge. line_poke
	// rewrites C9 bit 0 at the 3rd and 4th microseconds after an R8 toggle.
	output           pf_write,
	output           pf_value,
	output           pc9_write,
	output           pc9_value,
	output           line_poke,
	output           line_poke_bit,

	// Type-1 status register view (readback multiplexed by the wrapper).
	output           status_bit5,

	// Frame origin shared by display enable and the sampled R6 status.
	output           r6_origin
`ifdef SSM_S_PASSIVE_TRACE
 , output [3:0] S_TRACE_STATE
`endif
);


// IVM mode flag and the two-stage R8 toggle (ACCC §19.5.3 pp.209-210, panels
// pp.211-212, §19.8.2 p.226).
//
// An R8 write that changes the mode arms tog_stage. Stage A (3rd us) runs on
// the next CLKEN and stage B (4th us) on the one after. ivm keeps the old
// mode until stage A. A second toggle during these stages is ignored. The
// ACCC shows only one OUT at a time.
reg [1:0] tog_stage;   // 0 idle, 1 stage A pending, 2 stage B pending
reg       tog_enter;
reg       ivm;

wire r8_write_hit = CRTC_TYPE & r8_write;
wire r8_toggle_write = r8_write_hit & ((DI[1:0] == 2'b11) != ivm);

wire stage_a_edge = CLKEN && tog_stage == 2'd1;
wire stage_b_edge = CLKEN && tog_stage == 2'd2;

// MODEL LIMIT [C1-IVM-STAGE-A-LINE-END]: when stage A falls on a line end,
// the counters already use the new mode on that edge. The ACCC does not order
// the two events (§19.5.3 p.210, §19.8.2 p.226). A measured frame length
// supports this order.
wire count_ivm = stage_a_edge ? tog_enter : ivm;

// Stage A (3rd us, §19.5.3 p.210): the parity of the new C9 is C9.0, xor C4.0
// when R9 is even, and C9.0 takes that value at once. This applies both on
// entry and on exit, as the four X=1 panels 4(D), 2(B), 12(L) and 1(A) show.
// Each stage reads C4 and R9 on its own edge.
wire ivm_row_parity = row[0] & ~R9_v_max_line[0];
wire stage_a_pc9 = line[0] ^ ivm_row_parity;

// Stage B (4th us, §19.5.3 p.210). On entry, an even ParityFrame sets
// ParityC9 to C4.0 for even R9 and to 0 for odd R9. ParityFrame then becomes
// ParityFrame and (ParityC9 xor X). It changes to even, except when
// ParityFrame and ParityC9 were both odd. On exit, ParityFrame and C9.0 both
// take ParityC9.
wire stage_b_pc9_value = parity_frame ? parity_c9 : ivm_row_parity;
wire stage_b_pf_value = parity_frame & (stage_b_pc9_value ^ ivm_row_parity);

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD) begin
		tog_stage <= 2'd0;
		tog_enter <= 0;
		ivm <= 0;
	end
	else if(CRTC_TYPE) begin
		if(r8_toggle_write && tog_stage == 2'd0) begin
			tog_stage <= 2'd1;
			tog_enter <= (DI[1:0] == 2'b11);
		end
		if(CLKEN) begin
			if(stage_a_edge) begin
				tog_stage <= 2'd2;
				ivm <= tog_enter;
			end
			else if(stage_b_edge) begin
				tog_stage <= 2'd0;
			end
			else if(tog_stage == 2'd0) begin
				// No toggle in progress: follow the register. IVM starts this
				// way when a snapshot load supplies R8=3 without a write.
				ivm <= (R8_interlace == 2'b11);
			end
		end
	end
	else begin
		// Type 0 is selected: do not keep toggle state for a later switch
		// back.
		tog_stage <= 2'd0;
		tog_enter <= 0;
		ivm <= 0;
	end
end


// IVM counting (ACCC §19.8.2 p.226): with even R9, increment C9 first. Then
// compare without bit 0. On a match, restart C9 from the toggled ParityC9.
// Otherwise advance by two, whatever the parity of R9. C9 carries the parity
// itself. Type 1 has no separate C9.VMA.
wire [4:0] c9_pre = line + {4'd0, ~R9_v_max_line[0]};
wire ivm_row_end = (c9_pre[4:1] == R9_v_max_line[4:1]);
wire [4:0] c9_ivm_step = R9_v_max_line[0] ? (c9_pre + 5'd2)
                                          : (c9_pre + 5'd1);
// The concatenation keeps the inversion one bit wide. A bare ~parity_c9 would
// be extended to 5 bits first and give 5'b11111.
wire [4:0] pc9_toggled = {4'b0000, R9_v_max_line[0] ? parity_c9
                                                    : ~parity_c9};

wire [4:0] crtc1_line_max = R9_v_max_line;

// RFD ("Rupture For Dummies") is armed by an R5 write from zero to nonzero on
// C0=R0 (ACCC §11.6 pp.89-90). Test the old R5 and C0 on the first clock of
// the write, because the register file updates at once. Hold the event until
// CLKEN, or use it directly if the write falls on CLKEN. A write held over
// several clocks cannot trigger twice.
wire r5_write_hit = CRTC_TYPE & r5_write;
wire rfd_r5_accept = nRESET && !SNA_LOAD && hcc_last && r5_write_hit &&
                     (R5_v_total_adj == 0) && (|DI[4:0]);
reg rfd_r5_write_pending;
wire rfd_arm = nRESET && !SNA_LOAD && CRTC_TYPE && CLKEN &&
               (rfd_r5_accept || rfd_r5_write_pending);
wire [4:0] crtc1_rollover_r5 = (CLKEN && rfd_r5_accept) ? DI[4:0] : R5_v_total_adj;
always @(posedge CLOCK) begin
    if(!nRESET || SNA_LOAD || !CRTC_TYPE || CLKEN)
        rfd_r5_write_pending <= 0;
    else if(rfd_r5_accept)
        rfd_r5_write_pending <= 1;
end

// Adjustment ends when C5+1 equals R5 at a line end. R5=0 never matches (ACCC
// v1.10 §11.3.2).
// Every even interlace frame gains one physical line after its R5 lines, if
// any (ACCC §19.6.2 p.217).
// MODEL LIMIT [C1-ADDED-LINE-COUNT]: when R5 divides R9+1, C4 advances into
// the extra line. Otherwise the ordinary C9/C4 count continues through it.
// The p.217 wording and the p.85 examples disagree on this condition. It
// affects C4 only, not the existence of the line.
wire [5:0] type1_r9p1 = {1'b0, R9_v_max_line} + 6'd1;
wire       type1_add_cond = (|R5_v_total_adj) &&
							((type1_r9p1 % {1'b0, R5_v_total_adj}) == 6'd0);
wire       type1_add_armed = R8_interlace[0] && !parity_frame;
wire       rollover_r5_positive = |crtc1_rollover_r5;
wire       crtc1_adj_end = CRTC_TYPE & in_adj & ({1'b0, c5} + 6'd1 == {1'b0, crtc1_rollover_r5}) & rollover_r5_positive;

// Outside adjustment C4 is also compared by equality (ACCC v1.10 §12).
wire       row_last_w = (row == R4_v_total);
assign     row_last = row_last_w;

// C9 is compared by equality only (ACCC v1.10 §10.3). If R9 becomes 0 while
// C9>0, C9 runs to 31 and wraps, so there is no shortcut for a zero limit.
wire       line_last_w = (line == crtc1_line_max);

// R5 adjustment keeps the IVM C9/C4 counting (ACCC §11.8 p.93, §19.8.2
// p.226). With R9=7 an IVM row has four physical lines, also while C5 counts.
// The counters, address and VSYNC all use this row end. The end of C5 and the
// added line force their own row and frame ends.
wire       ordinary_row_last = count_ivm ? ivm_row_end : line_last_w;
// A live comparison, whether or not a row advances. The terminal write below
// can keep an earlier match.
wire       ordinary_frame_match = row_last_w && ordinary_row_last;

// The added line follows the end of adjustment, or the ordinary frame end
// when R5=0. It always ends the frame itself.
reg        type1_add_line_active;
`ifdef SSM_S_PASSIVE_TRACE
assign S_TRACE_STATE = {ivm, tog_stage, type1_add_line_active};
`endif
wire       type1_add_intercept = line_new && type1_add_armed &&
                                 !type1_add_line_active &&
                                 (in_adj ? crtc1_adj_end :
                                  (ordinary_frame_match && !rollover_r5_positive));
// Defined after r6_origin.
reg        adj_exit_write_capture;
reg        adj_state_retired;
wire       adj_retired_origin;
wire       crtc1_adj_end_eff = crtc1_adj_end || adj_retired_origin ||
							   (type1_add_line_active && line_new);

// An R4 or R9 write on C0=R0 cannot cancel adjustment when the old C4=R4 and
// C9=R9 both matched (ACCC §11.2.4 p.85). Record the match before the
// register file changes. Only the entry is kept. The new R4/R9 still control
// C4 and C9.
wire adj_terminal_write_accept = nRESET && !SNA_LOAD && CRTC_TYPE &&
                                hcc_last && !in_adj && !type1_add_line_active &&
                                ordinary_frame_match &&
                                (|R5_v_total_adj) && (r4_write || r9_write);
wire adj_terminal_positive_r4 = adj_terminal_write_accept &&
                                r4_write && (|DI[6:0]);
reg adj_terminal_write_pending;
reg adj_terminal_positive_r4_pending;
always @(posedge CLOCK) begin
    if(!nRESET || SNA_LOAD || !CRTC_TYPE || CLKEN) begin
        adj_terminal_write_pending <= 0;
        adj_terminal_positive_r4_pending <= 0;
    end
    else if(adj_terminal_write_accept) begin
        adj_terminal_write_pending <= 1;
        adj_terminal_positive_r4_pending <= adj_terminal_positive_r4;
    end
end
// Consumed once, at the character boundary. If a changed R0 moves the line
// end, the exception does not carry over to a later character.
wire adj_terminal_entry = hcc_end &&
                          (adj_terminal_write_accept || adj_terminal_write_pending);

wire       line_limit_match = type1_add_line_active ? 1'b1 : in_adj ? crtc1_adj_end_eff :
                                ordinary_row_last;
wire       type1_adj_counter_end = crtc1_adj_end_eff &&
                                  (!type1_add_intercept || type1_add_cond);
wire       line_row_event = type1_add_line_active ? 1'b1 :
                           in_adj ? (ordinary_row_last | type1_adj_counter_end) :
                                    ordinary_row_last;
wire       line_row_structure_last = in_adj ? ordinary_row_last : line_limit_match;
assign     line_last = line_limit_match;
assign     line_new = hcc_end;

// A terminal R9 write can admit adjustment while the new R9 delays the first
// C4 advance (ACCC §11.2.4 p.85). The lines before that advance already count
// toward R5. Remember that the row end is outstanding, so that its match does
// not restart the adjustment. R5=0 clears the flag.
reg adj_entry_row_pending;
always @(posedge CLOCK) begin
    if(!nRESET || SNA_LOAD || !CRTC_TYPE || !(|R5_v_total_adj))
        adj_entry_row_pending <= 0;
    else if(CLKEN && line_new) begin
        if(!in_adj)
            adj_entry_row_pending <= frame_adj && !ordinary_row_last;
        else if(ordinary_row_last || crtc1_adj_end_eff)
            adj_entry_row_pending <= 0;
    end
end

// Second RFD trigger on CRTC 1 (ACCC §13.7.1.2 p.126). An OUT(C),reg8 that
// widens R0 on C0=R0 of the frame's last line (C9=R9, C4=R4, R5=0, no
// adjustment) does not end that line, because the new total already applies
// to this line end (§13.6.2 p.124). The line runs on. Where it really ends,
// RFD arms if C9 differs from R9. If only C4 differs from R4, it arms on an
// even ParityFrame only.
// MODEL LIMIT [C1-RFD-R0-WIDEN]: the extension is limited to the frame's last
// line, the only case described. Whether R0 widening on C0=R0 extends other
// lines is unknown.
// Every term below requires CRTC_TYPE.
wire r0_write_hit = CRTC_TYPE & r0_write;
wire rfd_r0_write_accept = nRESET & ~SNA_LOAD & hcc_last & r0_write_hit &
                                 ({1'b0, DI} > {1'b0, R0_h_total}) &
                                 (line == crtc1_line_max) &
                                 (row == R4_v_total) &
                                 (R5_v_total_adj == 0) & ~in_adj;
// Capture C0=R0 and the last-line match before the register write changes
// them. The extended line starts at the next CLKEN. Later R4/R9 writes are
// read when it ends.
reg rfd_r0_write_pending;
wire rfd_r0_widen_at_last_line = nRESET && !SNA_LOAD && CRTC_TYPE && CLKEN &&
                                (rfd_r0_write_accept || rfd_r0_write_pending);
always @(posedge CLOCK) begin
    if(!nRESET || SNA_LOAD || !CRTC_TYPE || CLKEN)
        rfd_r0_write_pending <= 0;
    else if(rfd_r0_write_accept)
        rfd_r0_write_pending <= 1;
end
assign rfd_r0_extend = rfd_r0_widen_at_last_line;

// If C9 differs from R9 at the end of the extended line, RFD always arms. If
// only C4 differs from R4, R12/R13 are taken one frame in two, when
// ParityFrame is even (ACCC §13.7.1.2 p.126).
wire rfd_r0_cancelled = (line != crtc1_line_max) |
                        ((row != R4_v_total) & ~parity_frame);
// Decide only at the real end of the extended line. Another accepted
// extension postpones the decision.
wire rfd_r0_arm = rfd_r0_pending & CLKEN & hcc_end & rfd_r0_cancelled;

// CRTC 1 counts adjustment lines in a separate C5 (ACCC v1.10 §11.1),
// whatever the C9/C4 row shape is (§11.8 p.93, §19.8.2 p.226).
always @(*) begin
	if(line_new) begin
		if(in_adj) begin
			if(crtc1_adj_end_eff) c5_next = 5'd0;
			// MODEL LIMIT [C1-ADJ-RESTART]: when C4=R4 and C9=R9 match again
			// during adjustment, C5 restarts. A photographed poll result
			// supports the restart after R5=0. Other cases beyond the
			// deferred first row are provisional.
			else if(!adj_entry_row_pending && ordinary_frame_match &&
			        rollover_r5_positive && !type1_add_line_active)
				c5_next = 5'd0;
			else c5_next = c5 + 1'd1;
		end
		else c5_next = 5'd0;
	end
	else c5_next = c5;
end

// The added line always ends the frame. Exclude adjustment entry there, even
// if live R4/R5 writes now match, or the wrapper would give adjustment
// priority over frame_new_w.
wire       frame_adj_CRTC1 = !in_adj && !type1_add_line_active &&
                             rollover_r5_positive &&
                             (ordinary_frame_match || adj_terminal_entry);
assign     frame_adj = frame_adj_CRTC1;
// R5=0 stops C5 from ending adjustment but leaves the ordinary C4=R4 reset
// active (ACCC §11.3.2 p.87, confirmed by Longshot on 2026-08-31). That reset is separate from row_frame_last, so
// C5 and adjustment continue. It uses the IVM row end (§11.8 p.93). An RFD
// write on this edge already counts as a positive R5 and takes the normal end
// instead.
wire       crtc1_stuck_r5_row_reset = in_adj && !rollover_r5_positive &&
                                     ordinary_frame_match;
wire       crtc1_stuck_r5_row_reset_event = crtc1_stuck_r5_row_reset &&
										 line_new;
wire       crtc1_row_frame_last = type1_add_line_active ||
                                 (!type1_add_intercept &&
                                  (in_adj ? crtc1_adj_end_eff :
                                   (row_last_w & ~frame_adj_CRTC1)));
assign     row_frame_last = crtc1_row_frame_last;
assign     row_next = (row_frame_last | crtc1_stuck_r5_row_reset) ? 7'd0 :
					 row + 1'd1;
assign     row_new = line_new & line_row_event;

wire       frame_new_w = row_new & row_frame_last;
// Display enable and the sampled R6 status share one origin (ACCC §18.1,
// §18.2.1 p.189, §21.3.3 p.247). It includes the C4=R4 reset during R5=0
// adjustment (§11.3.2 p.87), but not a seven-bit wrap of C4.
wire row_origin = frame_new_w | crtc1_stuck_r5_row_reset_event;
assign r6_origin = row_origin;

// R5 cleared to 0 during adjustment. The adjustment state is separate from
// C5: C5 loops, and the ordinary C4=R4 reset remains (ACCC §11.3.2 p.87).
// HARDWARE VERIFIED [C1-R5-CLEAR-RETIRE]: in the measured progressive cases,
// clearing a positive R5 after C5=0, or on C0=R0 of a terminal C5=0 line,
// retires adjustment, and the next R4/R9 match starts a true frame. Clearing
// it earlier on the C5=0 line keeps adjustment active.
// MODEL LIMIT [C1-R5-CLEAR-RETIRE]: applying this to every C0 and to every
// later line, such as a nonterminal C5=4, is inferred. So are clears during
// interlace and the exact boundary on the C5=0 line. A positive R5, interlace,
// reset or a snapshot load cancels the retirement.
wire adj_exit_progressive = !R8_interlace[0] && !(r8_write_hit && DI[0]) &&
                            !ivm && !count_ivm && !type1_add_line_active;
wire adj_exit_write_accept = nRESET && !SNA_LOAD && r5_write_hit && !CLKEN &&
                             adj_exit_progressive && in_adj &&
                             (|R5_v_total_adj) && !(|DI[4:0]) &&
                             ((|c5) || (hcc_last && crtc1_adj_end));
wire adj_exit_zero_line_end = adj_exit_write_capture && CLKEN && hcc_end &&
                              in_adj && adj_exit_progressive &&
                              !(|R5_v_total_adj);
assign adj_retired_origin = nRESET && !SNA_LOAD && adj_state_retired &&
                            adj_exit_progressive &&
                            crtc1_stuck_r5_row_reset_event;

// The capture lasts until the end of its line. If R5 is still 0 there, it
// becomes a retirement, unless a cancel or a true frame takes priority.
wire adj_exit_cancel = !nRESET || SNA_LOAD || !CRTC_TYPE ||
                       !adj_exit_progressive || (r5_write_hit && (|DI[4:0]));
always @(posedge CLOCK) begin
    if(adj_exit_cancel || (CLKEN && hcc_end))
        adj_exit_write_capture <= 0;
    else if(adj_exit_write_accept)
        adj_exit_write_capture <= 1;

    if(adj_exit_cancel || (CLKEN && frame_new_w))
        adj_state_retired <= 0;
    else if(adj_exit_zero_line_end)
        adj_state_retired <= 1;
end


// At the origin, ParityC9 equals the new ParityFrame and an odd IVM frame
// starts at C9=1 (ACCC §19.5.3 p.209). C9 must restart from the newly toggled
// parity, not from the ordinary row-end value.
assign line_next = frame_new_w ? (count_ivm ? {4'b0000, ~parity_frame} : 5'd0)
                 : (in_adj && type1_adj_counter_end) ? 5'd0
                 : count_ivm  ? (ordinary_row_last ? pc9_toggled : c9_ivm_step)
                 :              (ordinary_row_last ? 5'd0 : line + 5'd1);

// Additional-line state: set at the intercepted end and cleared by the true
// origin that ends the line. The set term has priority on a shared edge. Both
// terms stay high for a whole character, so the flop is gated with CLKEN.
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | !CRTC_TYPE) type1_add_line_active <= 0;
	else if(CLKEN && type1_add_intercept) type1_add_line_active <= 1;
	else if(CLKEN && frame_new_w) type1_add_line_active <= 0;
end

// Parity updates for the wrapper's shared flops. ParityFrame toggles at every
// C4=C9=C0=0, whatever R8 holds (ACCC §19.5.3 p.209). ParityC9 toggles at
// each row end when R9 is even (§19.8.2 p.226), and C9 restarts from the
// toggled value.
// At the frame origin ParityC9 takes the new ParityFrame instead (§19.5.3),
// which has priority over the row-end toggle. Stage A and an entering stage B
// write ParityC9 explicitly and come first. A leaving stage B writes only
// ParityFrame.
wire c4_increment_toggle = row_new && !R9_v_max_line[0];
assign pc9_write = stage_a_edge || (stage_b_edge && tog_enter) ||
                   frame_new_w || c4_increment_toggle;
assign pc9_value = stage_a_edge ? stage_a_pc9 :
                   (stage_b_edge && tog_enter) ? stage_b_pc9_value :
                   frame_new_w ? ~parity_frame : ~parity_c9;
assign pf_write = stage_b_edge || frame_new_w;
assign pf_value = stage_b_edge ? (tog_enter ? stage_b_pf_value : parity_c9)
                                : ~parity_frame;
assign line_poke = stage_a_edge || stage_b_edge;
assign line_poke_bit = stage_a_edge ? stage_a_pc9 :
                       tog_enter    ? stage_b_pc9_value : parity_c9;

// RFD (ACCC §11.6-11.6.3 pp.89-92) uses the stored R5 together with the write
// data on the C0=R0 line end. rfd_arm feeds the reload and save terms below
// directly, so the armed state acts on that same line end. crtc1_rollover_r5
// does the same for adjustment (§11.4 p.88).

reg rfd_vma_flag;
reg rfd_parity_flag;
reg rfd_r0_pending;

// An RFD triggered by R5 on C9=R9 disables the reload of the address from
// R12/R13 (vma_flag) but keeps parity management armed (ACCC §11.6.1 p.90).
// The R0-widening route is different: when R4 changes while C9=R9 still
// holds, R12/R13 is used (§13.7.1.2 p.126).
wire rfd_vma_disarm_hit = rfd_arm & (line == crtc1_line_max);
wire rfd_vma_arm = (rfd_arm & (line != crtc1_line_max)) | rfd_r0_arm;
// HARDWARE VERIFIED [C1-RFD-PARITY]: the frame parity when RFD arms decides
// whether VMA' is saved. An IVM toggle later in the frame does not change it
// (ACCC §11.6.2 p.91).
// MODEL LIMIT [C1-RFD-PARITY]: only arming in an odd frame was measured.
// Keeping the save suppressed after an even arm, applying the rule to the
// R0-widening route, and giving the arm priority over a frame origin on the
// same edge are inferred.
wire rfd_parity_arm = (rfd_arm | rfd_r0_arm) & ~parity_frame;
wire rfd_parity_active = rfd_parity_flag | rfd_parity_arm;
wire rfd_vma_active = (rfd_vma_flag & ~rfd_vma_disarm_hit) | rfd_vma_arm;

// With R1>R0, C0=R1 never occurs, so C9=R9 alone ends the reload without
// saving VMA' (ACCC §11.6 p.89). The flag clears early in the last line,
// which is not visible because the frame origin reloads R12/R13 anyway.
wire rfd_r1_gt_r0_disarm = rfd_vma_flag &
                           (R1_h_displayed > R0_h_total) & line_last_w;

// If C4 was 0 just before adjustment began, VMA loads from R12/R13 while C4=1
// in adjustment (ACCC §11.2.4 p.85). A positive R4 write on the C0=R0 entry
// edge suppresses this reload. An R9 write there does not.
wire r4_positive_write_at_adj_entry = CRTC_TYPE & CLKEN & hcc_last &
									 r4_write & (|DI[6:0]);
wire crtc1_adj_entry_from_row0 = CRTC_TYPE & frame_adj_CRTC1 & (row == 0) &
                                    ~r4_positive_write_at_adj_entry &
                                    ~(adj_terminal_entry & adj_terminal_positive_r4_pending);
assign adj_from_row0 = crtc1_adj_entry_from_row0;
// The reload applies on the line end that enters C4=1 as well as within that
// row (ACCC §11.2.4 p.85). A terminal R9 write can delay that line end until
// after entry.
wire crtc1_adj_row1_reload = CRTC_TYPE &
    (crtc1_adj_entry_from_row0 |
     (in_adj & crtc1_adj_from_row0 &
      (((row == 1) & ~line_row_structure_last) |
       (row_new & (row == 0) & (row_next == 7'd1))))) & (hcc_next == 0);
wire crtc1_row0_reload = CRTC_TYPE &
							 (row_origin |
							  (~line_row_structure_last & (row == 0) & (hcc_next == 0)));
wire crtc1_rfd_reload = CRTC_TYPE & rfd_vma_active & (hcc_next == 0);
assign reload = crtc1_row0_reload | crtc1_adj_row1_reload | crtc1_rfd_reload;
assign row0_reload = crtc1_row0_reload;

// In IVM the VMA' save uses the same line-limit test, parity included (ACCC
// §19.8.1 p.221 note, with the CRTC 1 counting of §19.8.2).
wire row_addr_save_base = hcc == R1_h_displayed && line_row_structure_last;
// Entering and leaving IVM with odd R9 and even C9 makes the frame parity
// even. If RFD arms after that, the save fails and R12/R13 remains the line
// source. If RFD arms before, that happens from the next frame, whose origin
// has toggled the parity to odd (ACCC §11.6.2 pp.90-91). The parity tested is
// ParityFrame, "la parité courante du frame" (§11.6.1 p.90), not ParityC9.
assign row_addr_save = row_addr_save_base & ~rfd_parity_active;

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD) begin
		rfd_vma_flag <= 0;
		rfd_parity_flag <= 0;
		rfd_r0_pending <= 0;
	end
	else if(CRTC_TYPE) begin
		// Clear when the parity-gated save occurs, when R1>R0 and C9=R9, or
		// when RFD is triggered on C9=R9 (ACCC §11.6.1 p.90). A trigger on
		// another line of the row sets the flag.
		if((CLKEN && row_addr_save) | rfd_r1_gt_r0_disarm |
		   (rfd_arm & (line == crtc1_line_max)))
			rfd_vma_flag <= 0;
		else if(rfd_vma_arm) begin
			rfd_vma_flag <= 1;
		end
		// Once armed in an even frame, the save stays suppressed until the
		// frame ends (ACCC §11.6.2 p.91).
		if(rfd_parity_arm) begin
			rfd_parity_flag <= 1;
		end
		else if(CLKEN && frame_new_w)
			rfd_parity_flag <= 0;

		// Window for the R0-widening route (§13.7.1.2): opened by the
		// accepted write and closed at the real end of the extended line,
		// whether or not RFD arms there.
		if(CLKEN) begin
			if(rfd_r0_widen_at_last_line)
				rfd_r0_pending <= 1;
			else if(hcc_end)
				rfd_r0_pending <= 0;
		end
		// The optional chip variant "1-B" (RFD#10, §11.6.2 p.90) is not
		// modelled. Every nonzero R5 value behaves as on an ordinary CRTC 1.
	end
	else begin
		// Type 0 is selected: do not keep RFD state for a later switch back.
		rfd_vma_flag <= 0;
		rfd_parity_flag <= 0;
		rfd_r0_pending <= 0;
	end
end

// On an extended line the stored R0 still holds the old total for this edge.
// The real midpoint tick comes later in the line.
assign field_count_tick = (hcc_next == {1'b0, R0_h_total[7:1]});

// While adjustment continues, C4 reaches row+1 at a C9 wrap and may start
// VSYNC (ACCC v1.10 §16.1, §16.4.2). On the last adjustment line C4 returns
// to 0 instead and never reaches row+1. VSYNC starts on entry to C4=R7, and
// the IVM row end is used because C9 can differ from R9 on the last line of a
// row (§19.5.3 p.209).
assign vsync_line_fire = (((CRTC_TYPE && in_adj && !crtc1_adj_end &&
									 !crtc1_stuck_r5_row_reset) ?
								 (row + 1'd1) : row_next) == R7_v_sync_pos && line_row_structure_last);
assign vsc_load = 4'd0 - 1'd1;

// HARDWARE VERIFIED [C1-R7-IMMEDIATE]: an R7 write that matches C4 starts
// VSYNC at once, also when the write falls on a line change within the row
// (ACCC §16.4.2 p.171).

// In interlace, an R7 write accepted before the midpoint starts VSYNC at the
// midpoint (ACCC §19.7.1, §19.7.2 p.219). The write uses up vsync_allow now,
// and this flag carries the match to the midpoint tick.
reg type1_r7_mid_pending;
wire type1_r7_mid_now = CLKEN && field_count_tick;
assign r7_write_defer = CRTC_TYPE && R8_interlace[0] && vsync_mid &&
    (hcc < {1'b0, R0_h_total[7:1]}) && !type1_r7_mid_now;
assign r7_write_fire = !VSYNC_r && vsync_allow;
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || !CRTC_TYPE) type1_r7_mid_pending <= 0;
    else begin
        // The flag lasts for the current line. A later unequal R7 write
        // re-arms the comparison but does not cancel an accepted match.
        if (CLKEN && (line_new || (vsync_mid && field_count_tick)))
            type1_r7_mid_pending <= 0;
        if (r7_write && row == DI[6:0] && r7_write_fire &&
            r7_write_defer) type1_r7_mid_pending <= 1;
    end
end
assign r7_mid_fire = CRTC_TYPE && R8_interlace[0] && vsync_mid &&
    type1_r7_mid_pending && !VSYNC_r;


assign hsync_off = (hsc == R3_h_sync_width) || (R3_h_sync_width == 0);
assign de_index = 2'b00;

// An R6 write that equals C4, or is 0, closes display. Only equality also
// clears vde_r (ACCC §18.2.3 p.190). Any other value sets display to (C4 ==
// R6) || vde_r, so a later nonzero write reopens display after a mid-frame
// R6=0 unless vde_r blocks it. CRTC.v handles R6=0 on the last character of
// the outgoing frame.
assign r6_write_match = row == DI[6:0];
assign r6_vde_value = (r6_write_match || DI[6:0] == 0) ? 1'b0 :
                      (row == R6_v_displayed) || vde_r;

// Status bit 5 is a line-sampled view of the latched C4=R6 border condition.
// It is separate from vde: writing R6=0 while C4>0 also closes display but is
// not a C4=R6 match and must not set the status.
reg        r6_border_condition;
reg        status_bit5_r;
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD) begin
		r6_border_condition <= 0;
		status_bit5_r <= 0;
	end
	else if(CRTC_TYPE) begin
		if(CLKEN && row_new) begin
			// C4=C9=C0=0 clears the condition, even when R6=0 matches there.
			if(r6_origin) r6_border_condition <= 0;
			else if(row_next == R6_v_displayed) r6_border_condition <= 1;
		end

		if(r6_latch_write && r6_write_match) r6_border_condition <= 1;

		if(CLKEN && hcc_end) begin
			// A row change on this edge can set or clear the condition, so
			// sample its new state.
			if(r6_origin) status_bit5_r <= 0;
			else if(row_new && row_next == R6_v_displayed) status_bit5_r <= 1;
			else status_bit5_r <= r6_border_condition;
		end
	end
	else begin
		// Type 0 is selected: do not keep type-1 status for a later switch
		// back.
		r6_border_condition <= 0;
		status_bit5_r <= 0;
	end
end
assign status_bit5 = status_bit5_r;

endmodule
