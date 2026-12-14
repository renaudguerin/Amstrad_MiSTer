//============================================================================
//  ACCURACY REFERENCE
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//
//  The counter, sync, and video-pointer behaviour of this module follows The
//  Amstrad CPC CRTC Compendium v1.10, Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual rules
//  cite their ACCC section at the point of implementation.
//============================================================================
//
//  Type-1 CRTC engine (UM6845R-type behaviour selected by CRTC_TYPE=1).
//
//  This module holds every type-1-specific rule of this core: the C5
//  vertical-adjustment counter behaviour, the C4/C9 rollover rules, the
//  row-0/row-1 VMA reloads, the fixed 16-line VSYNC, the zero-width HSYNC
//  cut, the R6 bus-write display handling, and the type-1 status register
//  (bit 5), whose flops are private state cleared while another type is
//  selected. All shared counters stay in the CRTC wrapper so a live
//  CRTC_TYPE change continues counting from the same state, exactly as one
//  physical chip would.
//
//  CRTC_TYPE is an input here in its "this type is selected" sense: outputs
//  that the original shared machine gated on it stay gated on it.

module crtc_type1_engine
(
	input            CLOCK,
	input            CLKEN,
	input            nCLKEN,
	input            nRESET,
	input            CRTC_TYPE,
	input            SNA_LOAD,

	input            ENABLE,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	input      [4:0] addr,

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

	// Wrapper-owned interlace parity state (ACCC v1.10 ch.19; shared flops
	// so a live CRTC_TYPE switch continues from the same state).  The engine
	// reads them and contributes the type-1 update decisions.
	input            parity_frame,
	input            parity_c9,
	// Resolved shared MID phase includes the canonical accepting-edge parity.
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
	// The section 20.3.2 row-0 arm of reload alone (frame origin and every
	// non-final row-0 line boundary).  The wrapper loads this term from the
	// post-edge register file so a same-edge R12/R13 write is caught.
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
	output           r6_vde_write,
	output           r6_vde_value,
	output           r6_vder_write,
	output           r6_vder_value,

	// Same-edge R0-widening line-extension request for the section
	// 13.7.1.2 trigger route.  The wrapper owns the shared C0 counter, so
	// this term defers its line-end strobe there; the engine consumes the
	// deferred strobe back as hcc_end.
	output           rfd_r0_extend,

	// Interlace parity updates (F10, ACCC v1.10 sections 19.5.3 and
	// 19.8.2).  pf_write/pc9_write strobes the wrapper's shared flops to
	// the given value on the current edge; line_poke writes C9's bit 0
	// mid-line at the documented 3rd/4th-us stage edges.
	output           pf_write,
	output           pf_value,
	output           pc9_write,
	output           pc9_value,
	output           line_poke,
	output           line_poke_bit,

	// Type-1 status register view (readback multiplexed by the wrapper).
	output           status_bit5,

	// Shared R6-border origin for wrapper display and sampled status.
	output           r6_origin
`ifdef SSM_S_PASSIVE_TRACE
 , output [3:0] S_TRACE_STATE
`endif
);

/* verilator lint_off WIDTH */

// ------------------------------------------------------------------
// F10: IVM mode flag and the two-stage R8-toggle update (ACCC v1.11
// sections 19.5.3 p.209-210 and 19.8.2 p.226; the 16 SHAKER 22C/3 panels
// pp.211-212).
//
// The former interlace approximation -- C9 stepping by 2 with bit 0 masked
// and the line limit halved via `R9 & ~interlace` -- is replaced by the ivm
// flag and the section 19.8.2 counting below.  The wrapper keeps using R8's
// bit 0 for the FIELD output convention.
//
// ivm holds the registered mode between toggle edges. It changes on
// stage A; count_ivm also exposes that publication to counter consumers
// on the same edge. Entering and leaving writes keep the prior mode until
// stage A. tog_stage runs the documented two-stage update: armed by the
// bus write (register-file timing), stage A (3rd us) at the next CLKEN
// edge, stage B (4th us) at the one after.  A second toggle write while a
// stage pair is in flight is ignored (the source documents one OUT at a
// time; a back-to-back pair is unpinned).
reg [1:0] tog_stage;   // 0 idle, 1 stage A pending, 2 stage B pending
reg       tog_enter;
reg       ivm;

wire r8_write_hit = CRTC_TYPE & ENABLE & RS & ~nCS & ~R_nW & (addr == 5'd08);
wire r8_toggle_write = r8_write_hit & ((DI[1:0] == 2'b11) != ivm);

wire stage_a_edge = CLKEN && tog_stage == 2'd1;
wire stage_b_edge = CLKEN && tog_stage == 2'd2;

// French §19.5.3 p.210 pins both parity stages and §19.8.2 p.226 counts
// when C0 goes to 0; neither orders a coincident stage A and line end.
// Inference from physical B9 Page B FRAME SIZE=#2740 at C0=#3F (one line
// less than #2780): counter consumers use the mode published on stage A
// itself. Parity stages and the wrapper's poke arbitration are unchanged.
wire count_ivm = stage_a_edge ? tog_enter : ivm;

// Stage A (3rd us, p.210): the parity of the new C9 is the current C9.0
// xor, when R9 is even, C4.0 -- and C9.0 takes that value immediately, in
// BOTH directions.  p.210 states the 3rd-us rule once ("when R8 changes
// from 3 to 0 or vice versa") and the leaving 4th-us rule is only
// ParityFrame = ParityC9; the four X=1 panels (4(D), 2(B), 12(L), 1(A))
// draw C9.0 changing in the leaving write's 3rd-us column, one character
// before the off cell.  (Review finding B-1, 2026-08-25.)
wire stage_a_x = row[0] & ~R9_v_max_line[0];
wire stage_a_pc9 = line[0] ^ stage_a_x;

// Stage B (4th us, p.210).  Entering IVM: an even ParityFrame re-points
// ParityC9 at C4.0-and-not-R9.0, then ParityFrame := ParityFrame and
// (ParityC9 xor X); for an odd ParityFrame the formula reduces to the old
// C9.0 -- the documented "changes to even, except when ParityFrame and
// ParityC9 were odd" clause.  Leaving IVM: ParityFrame := ParityC9 and
// C9.0 := ParityC9 (the "deactivation modifies C9" clause).
wire stage_b_x = row[0] & ~R9_v_max_line[0];
wire stage_b_pc9_value = parity_frame ? parity_c9 : stage_b_x;
wire stage_b_pf_value = parity_frame & (stage_b_pc9_value ^ stage_b_x);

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
				// No toggle in flight: track the register.  This is what
				// engages IVM when R8=3 is already programmed at reset or
				// arrives through a snapshot load -- there is no toggle
				// write to run the stage machine in that case.
				ivm <= (R8_interlace == 2'b11);
			end
		end
	end
	else begin
		// The type input is live: do not preserve hidden IVM toggle state
		// across a round-trip through type 0.
		tog_stage <= 2'd0;
		tog_enter <= 0;
		ivm <= 0;
	end
end

// Parity update decisions for the wrapper's shared flops are defined below,
// after frame_new_w / row_new exist.

// Section 19.8.2 counting while IVM is active (p.226): pre-increment C9
// when R9 is even, compare with bit 0 masked, and on a match restart C9
// from the toggled ParityC9; otherwise advance by two regardless of R9
// parity.  Type 1 has no separate C9.VMA -- C9 itself carries the parity.
wire [5:0] c9_pre = {1'b0, line} + (R9_v_max_line[0] ? 6'd0 : 6'd1);
wire ivm_row_end = ((c9_pre[4:0] & 5'b11110) == (R9_v_max_line & 5'b11110));
wire [4:0] c9_ivm_step = R9_v_max_line[0] ? (c9_pre[4:0] + 5'd2)
                                          : (c9_pre[4:0] + 5'd1);
// The concat forces 1-bit context for the invert: a bare `~parity_c9`
// arm would be widened to 5 bits first and ~{4'b0, pc9} = 5'b11111.
wire [4:0] pc9_toggled = {4'b0000, R9_v_max_line[0] ? parity_c9
                                                    : ~parity_c9};

wire [4:0] crtc1_line_max = R9_v_max_line;

// French ACCC v1.11 section 11.6 pp.89-90: capture the R5 0->nonzero
// transition with the old register/C0 on the first system-clock write edge.
// Production CPU writes arrive between CLKENs; the register file updates
// immediately. Retain the qualified event until the character decision,
// with a bypass for a write accepted on CLKEN itself. A held write cannot
// recapture the transition because the stored R5 already has the new value.
wire r5_write_hit = CRTC_TYPE & ENABLE & RS & ~nCS & ~R_nW & (addr == 5'd05);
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

// ACCC v1.10 section 11.3.2: Type 1 adjustment ends when C5+1 reaches R5
// evaluated by equality at the line boundary. R5=0 never satisfies this comparison.
// French ACCC v1.11 section 19.6.2 p.217: every even interlace frame
// gains a physical line after its R5 lines, if any. The following paragraph's
// R9+1/R5 condition concerns C4 accounting, not existence of that line.
// Retain the established divisible-R5 counter path; otherwise adjustment
// continues its ordinary C9/C4 count into the extra line. The relationship
// between the p.217 multiple wording and the p.85 examples remains a source
// ambiguity; it must not suppress the independently specified physical line.
wire [5:0] type1_r9p1 = {1'b0, R9_v_max_line} + 6'd1;
wire       type1_add_cond = (|R5_v_total_adj) &&
							((type1_r9p1 % {1'b0, R5_v_total_adj}) == 6'd0);
wire       type1_add_armed = R8_interlace[0] && !parity_frame;
wire       rollover_r5_positive = |crtc1_rollover_r5;
wire       crtc1_adj_end = CRTC_TYPE & in_adj & ({1'b0, c5} + 6'd1 == {1'b0, crtc1_rollover_r5}) & rollover_r5_positive;

// ACCC v1.10 section 12: outside vertical adjustment C4 is equality-compared
// too.
wire       row_last_w = (row == R4_v_total);
assign     row_last = row_last_w;

// ACCC v1.10 section 10.3: C9 uses equality, never magnitude.  A zero limit
// reached from C9>0 must let C9 run to 31 and wrap, so no unconditional
// "limit is zero" match may short-circuit the comparison.
wire       line_last_w = (line == crtc1_line_max);

// French ACCC v1.11 §11.8 p93 explicitly keeps the §19.8.2 p226
// C9/C4 interlace counting during R5 adjustment: with R9=7 there are
// four physical lines per IVM row, including while C5 is counting.
// Share that ordinary row identity with its counter, VMA and VSYNC
// consumers. C5 completion and the independent added line still own
// their explicit forced row/frame events; they do not disable IVM.
wire       ordinary_row_last = count_ivm ? ivm_row_end : line_last_w;
// This is a live comparison, independent of whether a row actually
// advances. The terminal write below can retain an earlier match.
wire       ordinary_frame_match = row_last_w && ordinary_row_last;

// Intercept the adjustment end, or the ordinary frame end when R5=0.
// The additional line itself ends the frame unconditionally.
reg        type1_add_line_active;
`ifdef SSM_S_PASSIVE_TRACE
assign S_TRACE_STATE = {ivm, tog_stage, type1_add_line_active};
`endif
wire       type1_add_intercept = line_new && type1_add_armed &&
                                 !type1_add_line_active &&
                                 (in_adj ? crtc1_adj_end :
                                  (ordinary_frame_match && !rollover_r5_positive));
// Retired-state origin of a lost R5 terminal; defined after r6_origin.
reg        adj_exit_write_capture;
reg        adj_state_retired;
wire       adj_retired_origin;
wire       crtc1_adj_end_eff = crtc1_adj_end || adj_retired_origin ||
							   (type1_add_line_active && line_new);

// French ACCC v1.11 §11.2.4 p.85: an R4/R9 write on C0=R0
// cannot cancel adjustment when the old C4/R4 and C9/R9 matches hold.
// Preserve that qualification before the system-clock register publication;
// only entry is retained, while the new R4/R9 still govern C4/C9 counting.
wire adj_terminal_write_accept = nRESET && !SNA_LOAD && CRTC_TYPE &&
                                hcc_last && !in_adj && !type1_add_line_active &&
                                ordinary_frame_match &&
                                (|R5_v_total_adj) && ENABLE && RS && !nCS && !R_nW &&
                                ((addr == 5'd04) || (addr == 5'd09));
wire adj_terminal_positive_r4 = adj_terminal_write_accept &&
                                (addr == 5'd04) && (|DI[6:0]);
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
// The character boundary consumes this event once. A changed R0 that moves
// the actual line end cannot carry the exception into a later character.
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

// French ACCC v1.11 §11.2.4 p.85 describes a terminal R9 rewrite that
// admits adjustment while the new R9 delays the first C4 advance. The rasters
// before that advance already count toward R5. Remember the outstanding
// row boundary so its eventual match does not restart that same adjustment.
// An intervening R5=0 leaves the retained-management re-entry path eligible.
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

// French ACCC v1.11 section 13.7.1.2 p.126: a second RFD
// trigger route exists on CRTC 1.  Widening R0 with an OUT(C),reg8 write
// landing exactly at C0==R0 on the last line of the frame (C9==R9, C4==R4,
// R5==0, outside adjustment beforehand) does not end that line: per the
// French section 13.6.2 chronogram, p.124 ("just-in-time write considered
// this rollover") the widened total is used by this rollover's own
// decision, so
// the comparator match is overridden and the line runs on into the widened
// remainder.  If the last-line condition is then cancelled by R9/R4
// rewrites -- evaluated from the register state held at the line's actual
// end, matching the documented "(C9 != R9 by line end)" / "(C4 != R4 by
// line end)" variant definitions -- RFD arms exactly there and behaves
// like the R5-route state above.  The evidence at hand only covers the
// last-line recipe, so the continuation is gated to it; whether an
// arbitrary mid-frame widening write at C0==R0 also extends its line is
// deliberately left unmodeled pending sourced chronograms.
//
// Every term below requires CRTC_TYPE, so type 0 and ordinary type-1 R0
// writes keep their existing registered-comparator behaviour.
wire r0_write_hit = CRTC_TYPE & ENABLE & RS & ~nCS & ~R_nW & (addr == 5'd00);
wire rfd_r0_write_accept = nRESET & ~SNA_LOAD & hcc_last & r0_write_hit &
                                 ({1'b0, DI} > {1'b0, R0_h_total}) &
                                 (line == crtc1_line_max) &
                                 (row == R4_v_total) &
                                 (R5_v_total_adj == 0) & ~in_adj;
// Capture the old-R0 equality and last-line qualification before the
// system-clock register write destroys them. The extended-line window opens
// at the next CLKEN; subsequent R4/R9 cancellation remains live at its end.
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

// French ACCC v1.11 section 13.7.1.2 p.126: the R9 variant (C9 != R9 by the
// extended line end) always arms; the R4 variant (C9 == R9 still, C4 != R4)
// takes R12/R13 only on one frame in two, the even ParityFrame one.
wire rfd_r0_cancelled = (line != crtc1_line_max) |
                        ((row != R4_v_total) & ~parity_frame);
// Consume the RFD window only at the effective end of the extended line.
// A further qualified extension must postpone this decision as well.
wire rfd_r0_arm = rfd_r0_pending & CLKEN & hcc_end & rfd_r0_cancelled;

// ACCC v1.10 section 11.1 specifies that CRTC 1 has a separate C5 counter
// for vertical adjustment. C5 counts physical lines independently of the
// effective-mode C9/C4 row shape (§11.8 p93 / §19.8.2 p226).
always @(*) begin
	if(line_new) begin
		if(in_adj) begin
			if(crtc1_adj_end_eff) c5_next = 5'd0;
			// MODEL LIMIT (B26): SHAKER CE/02C9's photographed 0080
			// supports the abstract restart after retained adjustment.
			// Eligibility beyond the documented deferred first row remains
			// provisional. §§11.8/19.8.2 supply the effective IVM row end.
			else if(!adj_entry_row_pending && ordinary_frame_match &&
			        rollover_r5_positive && !type1_add_line_active)
				c5_next = 5'd0;
			else c5_next = c5 + 1'd1;
		end
		else c5_next = 5'd0;
	end
	else c5_next = c5;
end

// The added line already owns an unconditional canonical origin. Keep
// adjustment entry mutually exclusive even if live R4/R5 writes now match;
// otherwise the wrapper's adjustment priority contradicts frame_new_w.
wire       frame_adj_CRTC1 = !in_adj && !type1_add_line_active &&
                             rollover_r5_positive &&
                             (ordinary_frame_match || adj_terminal_entry);
assign     frame_adj = frame_adj_CRTC1;
// ACCC v1.11 section 11.3.2 p.86 plus the author's 2026-08-31 response to
// round-2 question 20: R5=0 prevents the C5 equality from ending vertical
// adjustment, but does not disable the ordinary C4==R4 reset.  Keep that
// reset separate from row_frame_last so C5 and adjustment remain active.
// Its row eligibility follows effective IVM as required by §11.8 p93;
// no C5 reset or management exit is inferred on this ordinary R4 reset.
// Use the rollover-effective R5 so a same-edge 0->positive RFD write retains
// the documented positive-R5 exit path rather than taking this reset.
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
// French ACCC v1.11 sections 18.1/18.2.1 p.189 and 21.3.3 p.247:
// display and sampled BORDER R6 share an origin. Q20 / section 11.3.2
// p.87 supplies the R4 reset while R5=0 adjustment remains active.
// A seven-bit C4 carry wrap alone is not this reset event.
wire row_origin = frame_new_w | crtc1_stuck_r5_row_reset_event;
assign r6_origin = row_origin;

// French ACCC v1.11 section 11.3.2 p.87 separates the internal additional-
// management state from the C5 counter: R5 becoming 0 during management
// leaves the state armed, C5 loops, and only the ordinary C4/R4 reset
// remains (author Q20). Section 11.2.4 p.85 latches the state's entry on
// the C0==R0 position from the old C4/R4 and C9/R9 matches while the new
// R4/R9 govern counting (adj_terminal_write_accept above).
//
// MODEL LIMIT (B26): an R5=0 write can lose the old terminal C5+1==R5
// match while retiring additional management. C5 continues counting on
// that line. The next R4/R9 rematch starts a true frame instead of Q20's
// row-only reset. The original E 02CA exact-R0 caller retains N then S 02D3
// prints the photographed 4E40. The original B1 caller clears R5 at C0=8
// on later terminal rasters with C5=2, 4 or 6. Retaining that match through
// the line end restores the three original strips and their ordinary VSYNC
// periods, matching AmSpirit. The physical C0 aperture is provisional.
// Exclude C5=0 from the earlier capture. The original CE first-raster
// clears at C0=2, 45 and 57 retain their existing 02C9 results.
// Progressive mode only. Positive R5, interlace, reset and snapshot load
// clear the capture. Standalone pin writes can also change R0 within an
// accepted character. The production T80 cannot issue both register
// transactions within that interval, so that pin sequence is unqualified.
wire adj_exit_progressive = !R8_interlace[0] && !(r8_write_hit && DI[0]) &&
                            !ivm && !count_ivm && !type1_add_line_active;
wire adj_exit_late_phase = hcc_last || (hcc >= 8'd8 && (|c5));
// HARDWARE VERIFIED: the stock 6128 CRTC1 gives 011111 after the later
// R5 reapplication. See Q20-C0 (shaker-c1-q20-stock-20261129) and
// the Q20 photo and WAIT readouts (shaker-q20-stock-readouts-20261129).
// Q20-R5-10 observes the 43-raster cadence after a positive match
// before rematch. See t08j/t08v/t08x.
// MODEL LIMIT (B26): arm retirement for the tested first-row clears
// at C9=1 or 2, including VS low. Q20 clears at C0=0 or near C0=20.
// Use C9 at live R4+1 so the E 03FC deferred row advance (t08w,
// French §11.2.4 p85) keeps its observed result independently of C5,
// including the C0=1 replay. Other write positions, rasters and live
// R4 rewrites remain unqualified.
wire adj_exit_first_row = in_adj && (line == 5'd1 || line == 5'd2) &&
                           (row == (R4_v_total + 7'd1)) && (|R5_v_total_adj);
wire adj_exit_write_accept = nRESET && !SNA_LOAD && r5_write_hit && !CLKEN &&
                             adj_exit_progressive && !(|DI[4:0]) &&
                             ((adj_exit_late_phase && crtc1_adj_end) ||
                              adj_exit_first_row);
wire adj_exit_zero_line_end = adj_exit_write_capture && CLKEN && hcc_end &&
                              in_adj && adj_exit_progressive &&
                              !(|R5_v_total_adj);
assign adj_retired_origin = nRESET && !SNA_LOAD && adj_state_retired &&
                            adj_exit_progressive &&
                            crtc1_stuck_r5_row_reset_event;

// The capture expires at every line end. A qualifying zero end transfers
// the previous capture to retirement unless cancellation or a true frame wins.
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


// French v1.11 section 19.5.3 p.209 aligns ParityC9 to the new frame
// parity at the origin.  Its worked table starts an odd IVM frame at C9=1,
// so the C9 restart must carry that same newly toggled parity rather than
// the ordinary row-end value derived from the old ParityC9.
assign line_next = frame_new_w ? (count_ivm ? {4'b0000, ~parity_frame} : 5'd0)
                 : (in_adj && type1_adj_counter_end) ? 5'd0
                 : count_ivm  ? (ordinary_row_last ? pc9_toggled : c9_ivm_step)
                 :              (ordinary_row_last ? 5'd0 : line + 5'd1);

// Additional-line state: set on the intercepted adjustment/frame end,
// cleared by the true origin that ends the added line. Intercept priority
// matters on the shared edge; CLKEN-gated for
// the same level-true-across-the-character reason as the type-0 flop.
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD | !CRTC_TYPE) type1_add_line_active <= 0;
	else if(CLKEN && type1_add_intercept) type1_add_line_active <= 1;
	else if(CLKEN && frame_new_w) type1_add_line_active <= 0;
end

// Parity update decisions for the wrapper's shared flops.  ParityFrame toggles
// at every C4=C9=C0=0 frame boundary regardless of R8 (French v1.11 section
// 19.5.3 p.209).  ParityC9 toggles at each C4-increment row end when R9 is even,
// per French v1.11 section 19.8.2 p.226; that match branch toggles the flop and
// restarts C9 from it as one step, including the C4=0 frame-boundary arm (review
// finding B-2).  At the frame origin, however, French section 19.5.3 explicitly
// assigns ParityC9=ParityFrame; BL-038/IA-2's even-R9 discriminator shows that
// this assignment must take priority over the row-end toggle.  Since both
// shared flops update on this edge, the assigned value is the newly toggled
// ParityFrame (the inversion of the old registered value).  Stage A and an
// entering stage B retain priority because they write ParityC9 explicitly;
// a leaving stage B writes only ParityFrame, so an origin or row-end write
// still supplies ParityC9 on that coincidence.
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

// ACCC v1.11 sections 11.6-11.6.3, pages 88-91: "Rupture For
// Dummies" is armed only by a type-1 R5 write from zero to nonzero that
// is visible on the C0=R0 rollover edge.  The register file and this engine
// sample the same CLOCK edge, so use the old stored R5 value together with
// the live write data.  Feeding rfd_arm into the combinational reload/save
// terms below makes the newly armed state participate in that same rollover
// rather than one line late.  crtc1_rollover_r5 above also makes the new
// value visible to adjustment entry/end on this edge (section 11.4 p.87).

reg rfd_vma_flag;
reg rfd_parity_flag;
reg rfd_r0_pending;

// Finding F17 (ACCC v1.11 §11.6.1 p.89): an RFD triggered on C9=R9 via the
// general R5-write route disables the state allowing VMA to be updated with
// R12/R13 (vma_flag), while parity management (parity_flag) remains armed.
// In contrast, the section 13.7.1.2 p.125 R0-widening R4-variant route
// (rfd_r0_arm) explicitly specifies that when R4 is modified during the
// extension while C9==R9 still holds, "R12/R13 is considered" (arms the
// VMA-source state).
wire rfd_vma_disarm_hit = rfd_arm & (line == crtc1_line_max);
wire rfd_vma_arm = (rfd_arm & (line != crtc1_line_max)) | rfd_r0_arm;
wire rfd_parity_active = rfd_parity_flag | rfd_arm | rfd_r0_arm;
wire rfd_vma_active = (rfd_vma_flag & ~rfd_vma_disarm_hit) | rfd_vma_arm;

// Section 11.6 p.88: when R1>R0, C0=R1 is unreachable, so the bare
// C9=R9 match deactivates the VMA-source state without a VMA' save.
// This term is level-triggered, so the flag clears at the first CLOCK
// edge inside the last line rather than at the match edge itself;
// that early clear is unobservable through MA because frame_new_w
// forces an R12/R13 reload at that same row boundary anyway.
wire rfd_r1_gt_r0_disarm = rfd_vma_flag &
                           (R1_h_displayed > R0_h_total) & line_last_w;

// Technical information sourced from ACCC v1.11 §11.2.4 p.85:
// If C4 was 0 immediately before adjustment began, VMA loads from R12/R13
// while C4==1 in adjustment.  A positive R4 rewrite on the exact C0=R0
// entry edge suppresses that reload; an R9 rewrite on the same edge does not.
wire r4_positive_write_at_adj_entry = CRTC_TYPE & CLKEN & hcc_last &
									 ENABLE & RS & ~nCS & ~R_nW &
									 (addr == 5'd04) & (|DI[6:0]);
wire crtc1_adj_entry_from_row0 = CRTC_TYPE & frame_adj_CRTC1 & (row == 0) &
                                    ~r4_positive_write_at_adj_entry &
                                    ~(adj_terminal_entry & adj_terminal_positive_r4_pending);
assign adj_from_row0 = crtc1_adj_entry_from_row0;
// French ACCC v1.11 §11.2.4 p.85: the retained row0-origin source
// applies on the boundary entering C4=1 as well as within that row.
// A live terminal R9 rewrite can defer this boundary until after entry.
wire crtc1_adj_row1_reload = CRTC_TYPE &
    (crtc1_adj_entry_from_row0 |
     (in_adj & crtc1_adj_from_row0 &
      (((row == 1) & ~line_row_structure_last) |
       (row_new & (row == 0) & (row_next == 7'd1))))) & !hcc_next;
wire crtc1_row0_reload = CRTC_TYPE &
							 (row_origin |
							  (~line_row_structure_last & !row & !hcc_next));
wire crtc1_rfd_reload = CRTC_TYPE & rfd_vma_active & !hcc_next;
assign reload = crtc1_row0_reload | crtc1_adj_row1_reload | crtc1_rfd_reload;
assign row0_reload = crtc1_row0_reload;

// The VMA' save shares the line-limit test, parity included while IVM is
// active (ACCC v1.11 section 19.8.1 p.221 Note for CRTC 0, with the CRTC 1
// counting in section 19.8.2: the C9=R9 / parity test also governs the VMA'
// assignment).
wire row_addr_save_base = hcc == R1_h_displayed && line_row_structure_last;
// French ACCC v1.11 section 11.6.2 pp.90-91: an IVM ON/OFF (R8=3 then 0,
// odd R9, even C9) fixes EVEN parity, and doing it before an RFD makes every
// frame case 1 (VMA' save fails, R12/R13 stays the line source); doing it
// after the RFD gives case 2 from the next frame, once the origin toggle has
// made the parity odd.  So even ParityFrame suppresses the RFD save.  Section
// 11.6.1 p.90 tests "la parité courante du frame": ParityFrame, not ParityC9,
// which toggles per row when R9 is even (19.5.3 p.209).  Its calling case 1
// the "odd" parity is read as the frame count, because the operational
// recipe and the SHAKER COPY and D9 photographs all need this polarity.
assign row_addr_save = row_addr_save_base &
                       (~rfd_parity_active | parity_frame);

always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD) begin
		rfd_vma_flag <= 0;
		rfd_parity_flag <= 0;
		rfd_r0_pending <= 0;
	end
	else if(CRTC_TYPE) begin
		// Clear only when the parity-gated save really fires, through
		// the R1>R0 bare-C9 route, or when an RFD is triggered on C9=R9
		// (ACCC v1.11 §11.6.1 p.89; F17). A same-edge trigger on C9!=R9
		// arms the source flag.
		if((CLKEN && row_addr_save) | rfd_r1_gt_r0_disarm |
		   (rfd_arm & (line == crtc1_line_max)))
			rfd_vma_flag <= 0;
		else if(rfd_vma_arm) begin
			rfd_vma_flag <= 1;
		end
		// French p.91: once armed, parity management cannot be disabled
		// "tant que le frame n'est pas terminé" -- it ends with the frame.
		// It also retires on a successful save (as in CPCSyntaxError), so
		// a later IVM ON/OFF in the same frame does not re-suppress saves.
		if(rfd_arm | rfd_r0_arm) begin
			rfd_parity_flag <= 1;
		end
		else if(CLKEN && (frame_new_w || row_addr_save))
			rfd_parity_flag <= 0;

		// Section 13.7.1.2 trigger window: opened only by the qualifying
		// widening write, closed by the next line end (the extended line's
		// actual end) whether or not that end arms. CLKEN consumes the
		// retained bus event; only the extended line end closes the window.
		if(CLKEN) begin
			if(rfd_r0_widen_at_last_line)
				rfd_r0_pending <= 1;
			else if(hcc_end)
				rfd_r0_pending <= 0;
		end
		// RFD#10, the optional "1-B" chip variant from section 11.6.2
		// p.90, is deliberately not modeled: this baseline implements the
		// ordinary CRTC-1 behavior for every nonzero R5 value.
	end
	else begin
		// CRTC_TYPE is live; do not preserve hidden type-1 RFD state
		// across a round-trip through type 0.
		rfd_vma_flag <= 0;
		rfd_parity_flag <= 0;
		rfd_r0_pending <= 0;
	end
end

// The half-line comparison reads the stored R0, which still holds the old
// total on the extend edge while hcc_next already carries R0_old+1; the
// extended line's genuine midpoint tick fires later in the remainder as
// usual.
assign field_count_tick = (hcc_next == {1'b0, R0_h_total[7:1]});

// ACCC v1.10 sections 16.1/16.4.2: while adjustment continues, C4 reaches
// row+1 at a C9 wrap and may fire VSYNC there.  On the adjustment-ending
// line C4 instead returns directly to row_next=0; comparing final-row+1
// would invent a C4 value the chip never reaches (review action A1).
// The VSYNC fires crossing into C4=R7.  line_row_structure_last (not the
// plain C9==R9 test) is the row-end test here: during IVM the wrap line's
// C9 differs from R9 on parity-short rows, and the section 19.5.3 p.209
// table starts the pulse at the first line of C4=R7 on every frame.
assign vsync_line_fire = (((CRTC_TYPE && in_adj && !crtc1_adj_end &&
									 !crtc1_stuck_r5_row_reset) ?
								 (row + 1'd1) : row_next) == R7_v_sync_pos && line_row_structure_last);
assign vsc_load = 4'd0 - 1'd1;

// MODEL LIMIT (B26): B6C1 on AmSpirit reports no VSYNC at the fifth-us
// OUTI on a nonterminal raster, where C4 still matches the new R7. Model
// the first clock after this raster carry as unavailable to immediate
// onset. The wrapper consumes the equality even if the bus write remains
// asserted. A later strobe in the same character can still start VSYNC.
// The original CPC 019D photo covers the terminal raster. French ACCC
// v1.11 §16.4.2 p171 specifies immediate onset without resolving this
// sub-character boundary. The nonterminal pin onset still needs measurement.
reg r7_raster_carry;
always @(posedge CLOCK) begin
    if(!nRESET || SNA_LOAD || !CRTC_TYPE) r7_raster_carry <= 0;
    else r7_raster_carry <= CLKEN && line_new && !row_new;
end

// French ACCC v1.11 sections 19.7.1/19.7.2 p.219: an eligible live
// type-1 comparison before the midpoint retains its MID onset. The write
// consumes vsync_allow now; this ticket carries that accepted comparison
// to the ordinary midpoint consumer without re-admitting a held write.
reg type1_r7_mid_pending;
wire r7_write_hit = ENABLE && RS && !nCS && !R_nW && addr == 5'd7;
wire type1_r7_mid_now = CLKEN && field_count_tick;
assign r7_write_defer = CRTC_TYPE && R8_interlace[0] && vsync_mid &&
    (hcc < {1'b0, R0_h_total[7:1]}) && !type1_r7_mid_now;
// Deferred MID onset keeps its own comparison and ticket.
assign r7_write_fire = !VSYNC_r && vsync_allow && (!r7_raster_carry || r7_write_defer);
always @(posedge CLOCK) begin
    if (!nRESET || SNA_LOAD || !CRTC_TYPE) type1_r7_mid_pending <= 0;
    else begin
        // Same line lifetime as the ordinary seam arm. A later unequal
        // R7 write re-arms comparisons; it does not revoke an accepted one.
        if (CLKEN && (line_new || (vsync_mid && field_count_tick)))
            type1_r7_mid_pending <= 0;
        if (r7_write_hit && row == DI[6:0] && r7_write_fire &&
            r7_write_defer) type1_r7_mid_pending <= 1;
    end
end
assign r7_mid_fire = CRTC_TYPE && R8_interlace[0] && vsync_mid &&
    type1_r7_mid_pending && !VSYNC_r;


assign hsync_off = (hsc == R3_h_sync_width) || (R3_h_sync_width == 0);
assign de_index = 2'b00;

// nCLKEN R6-write handling.  Program order in the original shared block:
// vde_r clears first, then three prioritised vde writes (copy delayed
// state, set on leaving the displayed row, clear) resolve last-wins to a
// single final value here.
wire r6w_a = (row != DI[6:0]) && (DI[6:0] != 0);
wire r6w_b = (row == R6_v_displayed) && (DI[6:0] != row);
wire r6w_c = (row == DI[6:0]) || (DI[6:0] == 0);
assign r6_vder_write = (row == DI[6:0]);
assign r6_vder_value = 1'b0;
assign r6_vde_write = r6w_a | r6w_b | r6w_c;
assign r6_vde_value = r6w_c ? 1'b0 : (r6w_b ? 1'b1 : vde_r);

// Type 1 status bit 5 is a line-sampled view of the sticky C4=R6 border
// condition.  Keep that condition separate from vde: writing R6=0 while
// C4>0 also forces vde low, but is not a C4=R6 match and must not set status.
reg        r6_border_condition;
reg        status_bit5_r;
always @(posedge CLOCK) begin
	if(~nRESET | SNA_LOAD) begin
		r6_border_condition <= 0;
		status_bit5_r <= 0;
	end
	else if(CRTC_TYPE) begin
		if(CLKEN && row_new) begin
			// C4=C9=C0=0 is explicitly outside the R6-border condition,
			// including the otherwise-equal R6=0 case at frame origin.
			if(r6_origin) r6_border_condition <= 0;
			else if(row_next == R6_v_displayed) r6_border_condition <= 1;
		end

		if(nCLKEN & ENABLE & RS & ~nCS & ~R_nW & addr == 5'd06 &
		   row == DI[6:0]) begin
			r6_border_condition <= 1;
		end

		if(CLKEN && hcc_end) begin
			// A row transition can assert or clear the condition on this
			// same line-end edge, so sample the resulting state rather than
			// the old flop.
			if(r6_origin) status_bit5_r <= 0;
			else if(row_new && row_next == R6_v_displayed) status_bit5_r <= 1;
			else status_bit5_r <= r6_border_condition;
		end
	end
	else begin
		// The type input is live.  Do not preserve hidden type-1 status when
		// the model runs as type 0 and is later switched back to type 1.
		r6_border_condition <= 0;
		status_bit5_r <= 0;
	end
end
assign status_bit5 = status_bit5_r;

endmodule
