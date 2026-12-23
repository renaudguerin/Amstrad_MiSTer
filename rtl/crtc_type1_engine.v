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
module crtc_type1_engine
(
	input            CLOCK,
	input            CLKEN,
	input            nRESET,
	input            CRTC_TYPE,
	input            SNA_LOAD,
	input            SNA_V3,
	input      [3:0] SNA_HSC,
	input            SNA_HS,

	input      [7:0] DI,
	input            r0_write,
	input            r4_write,
	input            r5_write,
	input            r7_write,
	input            r8_write,
	input            r9_write,
	input            r1_write,
	input            r6_write,
	input            nCLKEN,

	input      [7:0] R0_h_total,
	input      [7:0] R1_h_displayed,
	input      [7:0] R2_h_sync_pos,
	input      [3:0] R3_h_sync_width,
	input      [6:0] R4_v_total,
	input      [4:0] R5_v_total_adj,
	input      [6:0] R6_v_displayed,
	input      [6:0] R7_v_sync_pos,
	input      [1:0] R8_interlace,
	input      [4:0] R9_v_max_line,

	input            b0,
	input            b1,
	input            b5,
	input            b6,
	input            sna_ivm,
	input            sna_r9_odd,
	input      [6:0] SNA_ROW,
	input      [4:0] SNA_LINE,
	input      [4:0] SNA_VTA,
	input            SNA_ADJ,
	output reg [7:0] hcc,
	output     [4:0] line,
	output reg [6:0] row,
	output reg [4:0] c5,
	output reg       in_adj,
	output           line_new,

	input            SNA_VS,
	input            SNA_VS_PIN,
	input      [3:0] SNA_VSW,
	output reg       VSYNC,
	output reg       vs_active,
	output           FIELD,
	output reg       FRAME_FIELD,
	output     [3:0] vs_elapsed,
	input      [7:0] SNA_R0,
	input      [7:0] SNA_HCC,
	input      [6:0] SNA_R6,
	input            sna_hde,
	input            sna_vde,

	// Video pointer reload / save decisions.
	output           reload,
	// The row-0 part of reload alone: the frame origin and every line end
	// within row 0 except its last (§20.3.2). The wrapper loads it from
	// R12/R13 as they stand after the edge, so a write on that edge is taken.
	output           row0_reload,
	output           row_addr_save,

	// Output-stage terms.
	output reg [3:0] hsc,
	output reg       HSYNC,
	output reg       HSYNC_RESTART,
	output           DE,
	output reg       status_bit5
);


// UM6845R, French ACCC §§13.3,13.6.2,13.7.1 pp.115,124,126.
// HARDWARE VERIFIED [C1-HELD-ROLLOVER] M031 reads FFFF 0138 after
// OUTI R0=87 at h=63. M043 and M046 keep the old adjustment deadline.
// MODEL LIMIT [C1-HELD-ROLLOVER] B0 extends h alone. Enabled W0 feeds
// both comparisons even at CLKEN. B5 can arm RFD but only W5 changes C5.
wire [7:0] total = r0_write ? DI : R0_h_total;
wire step = hcc == total;
wire wrap = hcc == (b0 ? DI : total);
wire [7:0] hcc_next = wrap ? 8'd0 : hcc + 8'd1;
assign line_new = wrap;
wire [6:0] r4_now = r4_write ? DI[6:0] : R4_v_total;
wire [4:0] adjust = r5_write ? DI[4:0] : R5_v_total_adj;
wire [4:0] limit = r9_write ? DI[4:0] : R9_v_max_line;
wire [1:0] mode = r8_write ? DI[1:0] : R8_interlace;

// French ACCC §§19.5.3,19.8.2 pp.209–212,226. Store the raster before
// the odd-row inversion. AC, RA and the cursor see the same live decode.
// HARDWARE VERIFIED [C1-PROBE-2] Changing R9 parity removes the inversion.
// HARDWARE VERIFIED [C1-IVM-STAGE-A-LINE-END] The first edge counts in the new mode.
// MODEL LIMIT [C1-IVM-STAGE-A-LINE-END] On entry settle F and b.0
// together one character later, before any increment on that edge.
reg [4:0] base_raster;
reg parity_frame, ivm, settle;
assign line = {base_raster[4:1], base_raster[0] ^ (ivm && row[0] && !R9_v_max_line[0])};
wire count_ivm = &mode;
wire stage_a = ivm != count_ivm;
wire odd = parity_frame && (!settle || base_raster[0]);
wire [4:0] base = {base_raster[4:1], settle ? odd : base_raster[0]};
wire [4:0] decoded = {base[4:1], base[0] ^ (count_ivm && row[0] && !limit[0])};
wire [4:0] compared = decoded + {4'd0, !limit[0]};
wire ordinary_row_last = count_ivm ? compared[4:1] == limit[4:1] : base == limit;
wire row_last_w = row == r4_now;
wire pair_match = row_last_w && ordinary_row_last;

// MODEL LIMIT [C1-START-COMPARE] Sample on the first clock after CLKEN.
// Forward a newly enabled store, including R0 after a held split. A
// nonterminal character must forget both results (FR §11.2.4 p.85).
// MODEL LIMIT [C1-IVM-STAGE-A-LINE-END] Opening and end use the
// same comparator, including the settled low bit on the second edge.
reg char_start, frame_was_matched, r5_was_zero;
reg type1_add_line_active;
always @(posedge CLOCK) begin
	char_start <= CLKEN;
	if (!nRESET || SNA_LOAD) begin
		frame_was_matched <= 0;
		r5_was_zero <= 0;
	end else if (char_start) begin
		frame_was_matched <= step && !in_adj && !type1_add_line_active && pair_match;
		r5_was_zero <= step && adjust == 0;
	end
end

// French ACCC §§11.2.4,11.3.2,11.8,19.6.2 pp.85,87,93,217.
// HARDWARE VERIFIED [C1-R5-ZERO-MATCH] R5=0 completes on a frame pair
// even during adjustment. A positive rematch cannot restart C5.
// HARDWARE VERIFIED [C1-ADDED-LINE-COUNT] One extra line follows even
// interlace completion. Only its end changes the frame parity.
wire [4:0] next_c5 = c5 + 5'd1;
wire done = type1_add_line_active || (adjust == 0 ? pair_match : in_adj && next_c5 == adjust);
wire add_line = step && done && !type1_add_line_active && mode[0] && !odd;
wire frame_new_w = step && done && !add_line;
wire frame_adj_CRTC1 = step && !done && !in_adj && adjust != 0 &&
                       (pair_match || (frame_was_matched && !stage_a));
wire row_new = step && (ordinary_row_last || frame_new_w);
wire [6:0] row_next = frame_new_w ? 7'd0 : row + 7'd1;
wire [4:0] next_base = ordinary_row_last ? {4'd0, count_ivm && base[0]} :
                       base + (count_ivm ? 5'd2 : 5'd1);
wire incoming_odd = frame_new_w ? !odd : odd;
reg crtc1_adj_from_row0;

always @(posedge CLOCK) begin
	if (!nRESET) begin
		hcc <= 0;
		row <= 0;
		base_raster <= 0;
		in_adj <= 0;
		c5 <= 0;
		parity_frame <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		hcc <= SNA_HCC;
		row <= SNA_ROW;
		base_raster <= {SNA_LINE[4:1], SNA_LINE[0] ^ (sna_ivm && SNA_ROW[0] && !sna_r9_odd)};
		in_adj <= SNA_ADJ;
		c5 <= SNA_VTA;
		parity_frame <= 0;
	end else if (CLKEN) begin
		hcc <= hcc_next;
		parity_frame <= incoming_odd;
		if (row_new) row <= row_next;
		if (frame_new_w) base_raster <= {4'd0, count_ivm && incoming_odd};
		else if (step) base_raster <= next_base;
		else base_raster <= base;
		if (step) begin
			in_adj <= !done && (in_adj || frame_adj_CRTC1);
			c5 <= in_adj && !done ? next_c5 : 5'd0;
		end
	end

	// A register-only load supplies a mode, not an R8 transition.
	if (!nRESET || SNA_LOAD) begin
		ivm <= nRESET && sna_ivm;
		settle <= 0;
		type1_add_line_active <= 0;
		crtc1_adj_from_row0 <= 0;
	end else if (CLKEN) begin
		ivm <= count_ivm;
		settle <= stage_a && count_ivm;
		if (step) type1_add_line_active <= add_line;
		if (frame_adj_CRTC1) crtc1_adj_from_row0 <= crtc1_adj_entry_from_row0;
		else if (row_new && row_next != 1) crtc1_adj_from_row0 <= 0;
	end
end

// RFD uses the direct raster comparison and a separate held R5 bypass.
wire line_last_w = decoded == limit;
wire line_row_structure_last = ordinary_row_last || type1_add_line_active;
wire rfd_arm = CRTC_TYPE && CLKEN && step && r5_was_zero &&
               (adjust != 0 || (b5 && DI[4:0] != 0));

// French ACCC §13.7.1.2 p.126. Only W0 can postpone the vertical
// deadline. Remember an extension until the actual vertical step.
wire rfd_r0_widen_at_last_line = r0_write && hcc == R0_h_total && DI > hcc && line_last_w &&
                                 row_last_w && adjust == 0 && !in_adj && !type1_add_line_active;
wire rfd_r0_cancelled = !line_last_w || (!row_last_w && !parity_frame);
wire rfd_r0_arm = rfd_r0_pending && CLKEN && step && rfd_r0_cancelled;

reg rfd_vma_flag;
reg rfd_parity_flag;
reg rfd_r0_pending;

// An RFD triggered by R5 on C9=R9 disables the reload of the address from
// R12/R13 (vma_flag) but keeps parity management armed (ACCC §11.6.1 p.90).
// The R0-widening route is different: when R4 changes while C9=R9 still
// holds, R12/R13 is used (§13.7.1.2 p.126).
wire rfd_vma_disarm_hit = rfd_arm & line_last_w;
wire rfd_vma_arm = (rfd_arm & !line_last_w) | rfd_r0_arm;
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
wire crtc1_adj_entry_from_row0 = frame_adj_CRTC1 && row == 0 && row_last_w;
// The reload applies on the line end that enters C4=1 as well as within that
// row (ACCC §11.2.4 p.85). A terminal R9 write can delay that line end until
// after entry.
wire crtc1_adj_row1_reload = CRTC_TYPE &
    (crtc1_adj_entry_from_row0 |
     (in_adj & crtc1_adj_from_row0 &
      (((row == 1) & ~line_row_structure_last) |
       (row_new & (row == 0) & (row_next == 7'd1))))) & (hcc_next == 0);
// A held R0 split may already have reached origin while MA still increments.
// Give the additional line the same reload request at horizontal wrap.
wire crtc1_row0_reload = CRTC_TYPE && hcc_next == 0 &&
                         (frame_new_w || add_line || (!line_row_structure_last && row == 0));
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
		   (rfd_arm & line_last_w))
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
		if (rfd_r0_widen_at_last_line) rfd_r0_pending <= 1;
		else if (CLKEN && step) rfd_r0_pending <= 0;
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

// MODEL LIMIT [CRTC-FIELD] FIELD follows IVM immediately. ASCAL needs
// the even-high tag of the incoming frame to survive mode writes and the
// additional line (FR §19.7 p.219 for sync parity, ascal-field-test for polarity).
assign FIELD = (&R8_interlace) && !parity_frame;
always @(posedge CLOCK) begin
	if (!nRESET || (SNA_LOAD && SNA_V3)) FRAME_FIELD <= 0;
	else if (CLKEN && frame_new_w) FRAME_FIELD <= (&R8_interlace) && !incoming_odd;
end

// UM6845R, French ACCC §§13.3,14.2,16.4.2,19.7 pp.115,133,171,219.
// HARDWARE VERIFIED [C1-VSYNC-R0-ZERO]: R0=0 shortens an active pulse.
// MODEL LIMIT [C1-VSYNC-R0-ZERO]: count 32 half lines, coalescing zero
// and MID when they coincide. Even bare C0 overflow reaches zero.
function [7:0] mid_slot;
	input [7:0] line_total;
	reg [8:0] length;
	begin
		length = {1'b0, line_total} + 9'd1;
		mid_slot = line_total < 3 ? line_total : length[8:1] + 8'd1;
	end
endfunction

wire [7:0] slot = mid_slot(R0_h_total);
wire at_mid = hcc_next == slot;
wire tick = CLKEN && (hcc_next == 0 || at_mid);
reg [4:0] vs_age;
assign vs_elapsed = vs_age[4:1];
wire expires = tick && (&vs_age);

// HARDWARE VERIFIED [C1-R7-IMMEDIATE, C1-HELD-ROLLOVER]: an enabled
// direct write can still match the departing row. A held write waits.
// MODEL LIMIT [C1-MID-VSYNC-R8]: unequal writes rearm immediately.
// Only the incoming comparison can replace a pulse on its expiry tick.
reg vs_allow;
wire [6:0] vs_target = r7_write ? DI[6:0] : R7_v_sync_pos;
wire write_match = r7_write && row == vs_target && !(R8_interlace[0] && !parity_frame);
wire jit = write_match && vs_allow && !vs_active;
wire [7:0] jit_h = CLKEN ? hcc_next : hcc;
wire spent = slot != 0 && jit_h >= slot;

// HARDWARE VERIFIED [C1-MID-VSYNC-R8]: clearing interlace through MID
// cancels an even-field onset. MODEL LIMIT [C1-MID-VSYNC-R8]: compare
// live at MID (33 for R0=63), with no pending match from entry or W7.
wire [6:0] incoming_row = row_new ? row_next : row;
wire mid_mode = R8_interlace[0] && !incoming_odd;
wire compare = CLKEN && (mid_mode ? at_mid : row_new) && incoming_row == vs_target;
wire rearm = (CLKEN && incoming_row != row) || (r7_write && row != vs_target);
wire permitted = rearm || (vs_allow && !write_match);
wire launch = compare && permitted && (!vs_active || expires);

// MODEL LIMIT [CRTC-SNA-LATCHES]: AF omits the half tick. Recover it
// for active, direct pulses. A saved equality can still await MID.
wire [7:0] saved_slot = mid_slot(SNA_R0);
always @(posedge CLOCK) begin
	if (!nRESET) begin
		vs_allow <= 1;
		vs_active <= 0;
		vs_age <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		vs_allow <= !SNA_VS;
		vs_active <= SNA_VS;
		vs_age <= {SNA_VSW, SNA_VS && saved_slot != 0 && SNA_HCC >= saved_slot};
	end else begin
		vs_allow <= permitted && !compare;
		if (jit || launch) begin
			vs_active <= 1;
			vs_age <= {4'd0, jit && spent};
		end else if (vs_active && tick) begin
			if (expires) vs_active <= 0;
			else vs_age <= vs_age + 5'd1;
		end
	end
end

// MODEL LIMIT [C1-VSYNC-DELAY]: transport both edges four clocks
// beyond ordinary Type 0 publication (one Pixel-M2, FR §16.2.1 pp.161–162).
reg [3:0] vs_pipe;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		vs_pipe <= 0;
		VSYNC <= 0;
	end else if (SNA_LOAD) begin
		vs_pipe <= {4{SNA_V3 ? SNA_VS : vs_active}};
		VSYNC <= SNA_V3 ? SNA_VS_PIN : vs_active;
	end else begin
		vs_pipe <= {vs_pipe[2:0], vs_active};
		VSYNC <= vs_pipe[3];
	end
end

// UM6845R, French ACCC §§14.5–7 pp.136–143 and §15.3 pp.150,152.
// Start wins a simultaneous end. Zero stops the pin even after C3 passed it.
// MODEL LIMIT [C1-R3-JIT]: sample at +5 and reopen comparison at +17.
// HARDWARE VERIFIED [C1-HSYNC-INFINITE]: repeated width-one collisions
// keep the pulse running with no interrupt counter advance.
reg [4:0] hs_age;
reg hs_collision_seen;
wire hs_start = hcc == R2_h_sync_pos && R3_h_sync_width != 0;
wire hs_end = hsc == R3_h_sync_width;
wire hs_collision = hs_start && hs_end;
wire hs_sample = hs_age == 4 || hs_age[4];

always @(posedge CLOCK) begin
	HSYNC_RESTART <= 0;
	if (!nRESET) begin
		hs_age <= 0;
		hsc <= 0;
		HSYNC <= 0;
		hs_collision_seen <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		hs_age <= 0;
		hsc <= SNA_HSC;
		HSYNC <= SNA_HS;
		hs_collision_seen <= 0;
	end else begin
		if (CLKEN) begin
			hs_age <= 0;
			hsc <= HSYNC ? hsc + 1'd1 : 4'd0;
		end else if (!hs_age[4]) hs_age <= hs_age + 1'd1;

		if (!SNA_LOAD && hs_sample) begin
			HSYNC <= hs_start || (HSYNC && R3_h_sync_width != 0 && !hs_end);
			// MODEL LIMIT [C1-HSYNC-RESTART]: only the first sample
			// of a collision on an existing pulse restarts the GA delay.
			HSYNC_RESTART <= HSYNC && hs_collision && !hs_collision_seen;
		end
		if (CLKEN || SNA_LOAD) hs_collision_seen <= 0;
		else if (hs_sample) hs_collision_seen <= hs_collision;
	end
end

// HARDWARE VERIFIED [C1-PROBE-2] V5: a held R1 at 39 can move the
// end of paper past 40. MA still saves at the outgoing stored R1.
// French ACCC §§17.1–6 pp.177–188.
reg hde;
always @(posedge CLOCK) begin
	if (!nRESET) hde <= 0;
	else if (SNA_LOAD && SNA_V3) hde <= sna_hde;
	else if (CLKEN && hcc_next == (b1 ? DI : R1_h_displayed)) hde <= 0;
	else if (CLKEN && wrap) hde <= 1;
	else if (r1_write && hcc == DI) hde <= 0;
end

// French §§18.2.3,18.3.3 pp.190,192 (039C–039F). A new equality
// closes the frame. Equality carried through origin must not close
// it again. Zero alone masks the sampled byte until a positive write.
// Keep the previous sample, permission and published level separate:
// a write between fetches must not alter the byte already in flight.
reg was_equal, allowed, show;
wire [6:0] displayed = r6_write ? DI[6:0] : R6_v_displayed;
wire equal = (CLKEN ? incoming_row : row) == displayed;
wire hit = (CLKEN || nCLKEN) && equal && !was_equal;
wire origin = CLKEN && frame_new_w;
wire allow_next = (allowed || origin) && !hit;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		was_equal <= 0;
		allowed <= 0;
		show <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		was_equal <= SNA_ROW == SNA_R6;
		allowed <= sna_vde;
		show <= sna_vde;
	end else if (CLKEN || nCLKEN) begin
		was_equal <= equal;
		allowed <= allow_next;
		show <= allow_next && displayed != 0;
	end
end
assign DE = hde && show;

// French §21.3.3 p.247. Bit 5 publishes latched equality on the
// vertical step. A temporary zero mask is not a status event.
// HARDWARE VERIFIED [C1-HELD-ROLLOVER] M048–050 read early, even
// when only the held strobe reaches the opening character.
// MODEL LIMIT [C1-HELD-ROLLOVER] Only nonzero rows publish early:
// the tail of a write across origin must not undo the status clear.
reg border;
wire opening_write = (r6_write || b6) && hcc == 0 && line == 0 &&
                     row != 0 && row == DI[6:0];
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD || origin) begin
		border <= 0;
		status_bit5 <= 0;
	end else begin
		if (hit || opening_write) border <= 1;
		if (opening_write) status_bit5 <= 1;
		else if (CLKEN && step) status_bit5 <= border || hit;
	end
end

endmodule
