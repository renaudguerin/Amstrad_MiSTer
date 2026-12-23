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
// Type-1 CRTC engine (UM6845R behaviour), selected by the board under reset.
//
module crtc_type1_engine
(
	input            CLOCK,
	input            CLKEN,
	input            nCLKEN,
	input            nRESET,

	input      [4:0] addr,
	input            RS,
	input      [7:0] DI,
	output reg [7:0] DO,
	input    [127:0] regs,
	input     [15:0] enabled,
	input     [15:0] held,
	output reg [15:0] store,

	input            SNA_LOAD,
	input            SNA_V3,
	input    [127:0] SNA_REGS,
	input      [7:0] SNA_HCC,
	input      [6:0] SNA_ROW,
	input      [4:0] SNA_LINE,
	input      [4:0] SNA_VTA,
	input            SNA_ADJ,
	input      [3:0] SNA_HSC,
	input            SNA_HS,
	input            SNA_VS,
	input            SNA_VS_PIN,
	input      [3:0] SNA_VSW,

	output reg [7:0] hcc,
	output     [4:0] line,
	output reg [6:0] row,
	output reg [4:0] c5,
	output reg       in_adj,

	output reg       VSYNC,
	output reg       vs_active,
	output           FIELD,
	output reg       FRAME_FIELD,
	output     [3:0] vs_elapsed,

	output reg [13:0] MA,
	output           CURSOR,

	// Output-stage terms.
	output reg [3:0] hsc,
	output reg       HSYNC,
	output reg       HSYNC_RESTART,
	output           DE
);

// Stored operands use the snapshot byte layout, R0 in the low byte.
wire [7:0] R0_h_total      = regs[ 0 +: 8];
wire [7:0] R1_h_displayed  = regs[ 8 +: 8];
wire [7:0] R2_h_sync_pos   = regs[16 +: 8];
wire [3:0] R3_h_sync_width = regs[24 +: 4];
wire [6:0] R4_v_total      = regs[32 +: 7];
wire [4:0] R5_v_total_adj  = regs[40 +: 5];
wire [6:0] R6_v_displayed  = regs[48 +: 7];
wire [6:0] R7_v_sync_pos   = regs[56 +: 7];
wire [1:0] R8_interlace    = regs[64 +: 2];
wire [4:0] R9_v_max_line   = regs[72 +: 5];
wire [4:0] cursor_start    = regs[80 +: 5];
wire [4:0] cursor_end      = regs[88 +: 5];
wire [13:0] start_addr     = {regs[96 +: 6], regs[104 +: 8]};
wire [13:0] cursor_addr    = {regs[112 +: 6], regs[120 +: 8]};

// MODEL LIMIT [CRTC-SNA-LATCHES]: seed display from the loaded position
// and registers. V3 has no address history, so both pointers start at R12/13.
wire [7:0] SNA_R0 = SNA_REGS[ 0 +: 8];
wire [6:0] SNA_R6 = SNA_REGS[48 +: 7];
wire sna_r9_odd = SNA_REGS[72];
wire [13:0] sna_start = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
wire sna_ivm = &SNA_REGS[64 +: 2];
wire sna_hde = SNA_HCC < SNA_REGS[8 +: 8];
wire sna_vde = !SNA_ADJ && SNA_ROW < SNA_R6;

// French ACCC §§14.5.4,14.7.1 pp.140–143. The incoming character
// sees both horizontal comparisons before the repeated ENABLE store.
// HARDWARE VERIFIED [CRTC-R2-HELD-WRITE]: moving R2 away can cancel the pulse.
// HARDWARE VERIFIED [C1-R3-ZERO]: Type 1 OUTI zero leaves paper continuous.
// MODEL LIMIT [CRTC-HS-WINDOW]: held R3l also changes an old terminal.
always @* begin
	store = enabled;
	if (CLKEN) store[3:2] = enabled[3:2] | held[3:2];
	if (SNA_LOAD) store = 16'd0;
end

// Bn is a held Rn write sampled at CLKEN. It can feed a comparison
// before the enabled write (Wn) reaches storage.
wire b0 = CLKEN && held[0];
wire b1 = CLKEN && held[1];
wire b5 = CLKEN && held[5];
wire b6 = CLKEN && held[6];

// UM6845R, French ACCC §§13.3,13.6.2,13.7.1 pp.115,124,126.
// HARDWARE VERIFIED [C1-HELD-ROLLOVER] In crtc_probe2, trial M031 reads
// FFFF 0138 after OUTI R0=87 at h=63. M043 and M046 keep the old R5 deadline.
// MODEL LIMIT [C1-HELD-ROLLOVER] Held R0 (B0) affects only C0 wrap.
// Enabled R0 (W0) also sets the vertical deadline. B5 can arm the
// address reload below (RFD) but only W5 changes the C5 comparison.
wire [7:0] total = store[0] ? DI : R0_h_total;
wire step = hcc == total;
wire wrap = hcc == (b0 ? DI : total);
wire [7:0] hcc_next = wrap ? 8'd0 : hcc + 8'd1;
wire [6:0] r4_now = store[4] ? DI[6:0] : R4_v_total;
wire [4:0] adjust = store[5] ? DI[4:0] : R5_v_total_adj;
wire [4:0] limit = store[9] ? DI[4:0] : R9_v_max_line;
wire [1:0] mode = store[8] ? DI[1:0] : R8_interlace;

// French ACCC §§19.5.3,19.8.2 pp.209–212,226. Store the raster before
// the odd-row inversion. SNA byte AC, RA and CURSOR see the live decode.
// HARDWARE VERIFIED [C1-PROBE-2] Changing R9 parity removes the inversion.
// HARDWARE VERIFIED [C1-IVM-STAGE-A-LINE-END] SHAKER B9 page B shows
// FRAME SIZE=#2740 when R8 changes at C0=63.
// MODEL LIMIT [C1-IVM-STAGE-A-LINE-END] Stage A is the first CLKEN
// seeing IVM change. Count in the new mode then to fit that frame size.
// On entry, p.210 updates parity one character later. Removing the row
// XOR leaves frame parity (1 for odd) AND base_raster[0]. Set both
// bits to that result before counting. The order at line end is inferred.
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
reg in_extra_line;
always @(posedge CLOCK) begin
	char_start <= CLKEN;
	if (!nRESET || SNA_LOAD) begin
		frame_was_matched <= 0;
		r5_was_zero <= 0;
	end else if (char_start) begin
		frame_was_matched <= step && !in_adj && !in_extra_line && pair_match;
		r5_was_zero <= step && adjust == 0;
	end
end

// French ACCC §§11.2.4,11.3.2,11.8,19.6.2 pp.85,87,93,217.
// HARDWARE VERIFIED [C1-R5-ZERO-MATCH] R5=0 completes on a frame pair
// even during adjustment. A positive rematch cannot restart C5.
// HARDWARE VERIFIED [C1-ADDED-LINE-COUNT] One extra line follows even
// interlace completion. Only its end changes the frame parity.
wire [4:0] next_c5 = c5 + 5'd1;
wire done = in_extra_line || (adjust == 0 ? pair_match : in_adj && next_c5 == adjust);
wire add_line = step && done && !in_extra_line && mode[0] && !odd;
wire frame_new_w = step && done && !add_line;
wire start_adj = step && !done && !in_adj && adjust != 0 &&
                 (pair_match || (frame_was_matched && !stage_a));
wire row_new = step && (ordinary_row_last || frame_new_w);
wire [6:0] row_next = frame_new_w ? 7'd0 : row + 7'd1;
wire [4:0] next_base = ordinary_row_last ? {4'd0, count_ivm && base[0]} :
                       base + (count_ivm ? 5'd2 : 5'd1);
wire incoming_odd = frame_new_w ? !odd : odd;
wire [6:0] incoming_row = row_new ? row_next : row;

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
			in_adj <= !done && (in_adj || start_adj);
			c5 <= in_adj && !done ? next_c5 : 5'd0;
		end
	end

	// A register-only load supplies a mode, not an R8 transition.
	if (!nRESET || SNA_LOAD) begin
		ivm <= nRESET && sna_ivm;
		settle <= 0;
		in_extra_line <= 0;
	end else if (CLKEN) begin
		ivm <= count_ivm;
		settle <= stage_a && count_ivm;
		if (step) in_extra_line <= add_line;
	end
end

// RFD ("Rupture for Dummies", French §11.6 pp.89–92) lets a line
// reload R12/R13 outside row zero without restarting the counters.
// HARDWARE VERIFIED [C1-HELD-ROLLOVER] In RFDTEST (delay 5506)
// a held R5 can still arm RFD on the last character.
// MODEL LIMIT [C1-RFD-PARITY] A held arm misses the current reload.
// In RFDTEST it arms at the end of 4/0 and first shows the base on 4/2.
wire direct_last = decoded == limit;
wire ready5 = step && r5_was_zero && adjust != 0;
wire arm5 = ready5 || (step && r5_was_zero && b5 && DI[4:0] != 0);

// French §13.7.1.2 p.126. Only W0 can postpone the vertical deadline.
// MODEL LIMIT [C1-RFD-R0-WIDEN] Recheck the pair at the extended end.
reg extended;
wire widen = store[0] && hcc == R0_h_total && DI > hcc && direct_last &&
             row_last_w && adjust == 0 && !in_adj && !in_extra_line;
wire arm0 = extended && step && (!direct_last || (!row_last_w && !parity_frame));
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) extended <= 0;
	else if (widen) extended <= 1;
	else if (CLKEN && step) extended <= 0;
end

// HARDWARE VERIFIED [C1-RFD-PARITY] A later IVM toggle does not
// prevent the save after an odd arm. MODEL LIMIT [C1-RFD-PARITY]
// An even arm inhibits saves immediately and wins over origin.
// An R5 arm on the direct match ends base selection without a VMA' save.
// Saves use the ordinary IVM comparison (French §§11.6.1–2,19.8.2).
reg use_base, inhibit_save;
wire inhibit_now = (arm5 || arm0) && !parity_frame;
wire save_ma = hcc == R1_h_displayed && (ordinary_row_last || in_extra_line) &&
               !inhibit_save && !inhibit_now;

// French §§11.6,17.4.2,19.8.2 pp.89,184–185,226. MODEL LIMIT [C1-MA-SOURCE]
// Missing R1 leaves the source live. R1 above R0 releases it at the end of
// the row, on the comparison saves use, so both IVM fields agree. Test it
// only at the vertical step so a temporary excursion cannot release early.
wire release_base = save_ma || (direct_last && arm5) ||
                    (step && ordinary_row_last && R1_h_displayed > total);
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) begin
		use_base <= 0;
		inhibit_save <= 0;
	end else if (CLKEN) begin
		if (frame_new_w) use_base <= 1;
		else if (release_base) use_base <= 0;
		else if (arm5 || arm0) use_base <= 1;

		if (inhibit_now) inhibit_save <= 1;
		else if (frame_new_w) inhibit_save <= 0;
	end
end

// French §11.2.4 p.85. A terminal R4 change can cancel this source.
// R9 can instead defer entry into row one until after adjustment starts.
reg adj_from_zero;
wire enter_from_zero = start_adj && row == 0 && row_last_w;
wire adj_base = enter_from_zero || (adj_from_zero && in_adj && incoming_row == 1);
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) adj_from_zero <= 0;
	else if (CLKEN) begin
		if (start_adj) adj_from_zero <= enter_from_zero;
		else if (row_new && row_next != 1) adj_from_zero <= 0;
	end
end

// French §20.3.2 p.242. MODEL LIMIT [C1-MA-SOURCE] At incoming C0=0
// load live R12/R13 (including enabled writes) on row zero, entry to
// the added line, adj_base or arm0. Only use_base and ready5 yield to
// release. Without a base load, a real wrap takes VMA' including a
// same-edge save. Otherwise MA advances, even on bare C0 overflow.
wire [13:0] live_base = SNA_LOAD ? sna_start :
                        {store[12] ? DI[5:0] : start_addr[13:8],
                         store[13] ? DI : start_addr[7:0]};
wire load_base = hcc_next == 0 && (incoming_row == 0 || add_line || adj_base ||
                 arm0 || ((use_base || ready5) && !release_base));
reg [13:0] saved_ma;
always @(posedge CLOCK) begin
	if (SNA_LOAD && SNA_V3) begin
		saved_ma <= sna_start;
		MA <= sna_start;
	end else if (CLKEN) begin
		if (save_ma) saved_ma <= MA;
		if (load_base) MA <= live_base;
		else if (wrap) MA <= save_ma ? MA : saved_ma;
		else MA <= MA + 14'd1;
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
wire [6:0] vs_target = store[7] ? DI[6:0] : R7_v_sync_pos;
wire write_match = store[7] && row == vs_target && !(R8_interlace[0] && !parity_frame);
wire jit = write_match && vs_allow && !vs_active;
wire [7:0] jit_h = CLKEN ? hcc_next : hcc;
wire spent = slot != 0 && jit_h >= slot;

// HARDWARE VERIFIED [C1-MID-VSYNC-R8]: clearing interlace through MID
// cancels an even-field onset. MODEL LIMIT [C1-MID-VSYNC-R8]: compare
// live at MID (33 for R0=63), with no pending match from entry or W7.
wire mid_mode = R8_interlace[0] && !incoming_odd;
wire compare = CLKEN && (mid_mode ? at_mid : row_new) && incoming_row == vs_target;
wire rearm = (CLKEN && incoming_row != row) || (store[7] && row != vs_target);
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

// HARDWARE VERIFIED [C1-PROBE-2] On picture page V5 a held R1 at 39
// can extend paper past 40. MA still saves at the outgoing stored R1.
// French ACCC §§17.1–6 pp.177–188.
reg hde;
always @(posedge CLOCK) begin
	if (!nRESET) hde <= 0;
	else if (SNA_LOAD && SNA_V3) hde <= sna_hde;
	else if (CLKEN && hcc_next == (b1 ? DI : R1_h_displayed)) hde <= 0;
	else if (CLKEN && wrap) hde <= 1;
	else if (store[1] && hcc == DI) hde <= 0;
end

// French §§18.2.3,18.3.3 pp.190,192 (039C–039F). A new equality
// closes the frame. Equality carried through origin must not close
// it again. Zero alone masks the sampled byte until a positive write.
// Keep the previous sample, permission and published level separate:
// a write between fetches must not alter the byte already in flight.
reg was_equal, allowed, show;
wire [6:0] displayed = store[6] ? DI[6:0] : R6_v_displayed;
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
reg border, status_bit5;
wire opening_write = (store[6] || b6) && hcc == 0 && line == 0 &&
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

// French §22 p.250. MODEL LIMIT [CRTC-CURSOR] Compare the outgoing
// decoded raster, with start priority even across a frame boundary.
reg cursor_window;
always @(posedge CLOCK) begin
	if (!nRESET || (SNA_LOAD && SNA_V3)) cursor_window <= 0;
	else if (CLKEN) begin
		if (line == cursor_start) cursor_window <= 1;
		else if (line == cursor_end) cursor_window <= 0;
	end
end
// MODEL LIMIT [C0-R6-ROW-DISPLAY] The temporary R6=0 mask also hides CURSOR.
assign CURSOR = DE && cursor_window && MA == cursor_addr;

// French §§21.2–3 pp.245–247. No light pen is attached.
always @(*) begin
	if (!RS) DO = {2'b00, status_bit5, 5'b00000};
	else case (addr)
		14: DO = {2'b00, cursor_addr[13:8]};
		15: DO = cursor_addr[7:0];
		31: DO = 8'hff;
		default: DO = 0;
	endcase
end

endmodule
