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
//  selected by the board under reset.
//
module crtc_type0_engine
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
	output reg [6:0] r4_data,

	input            SNA_LOAD,
	input            SNA_V3,
	input    [127:0] SNA_REGS,
	input      [7:0] SNA_HCC,
	input      [6:0] SNA_ROW,
	input      [4:0] SNA_LINE,
	input            SNA_ADJ,
	input      [3:0] SNA_HSC,
	input            SNA_HS,
	input            SNA_VS,
	input            SNA_VS_PIN,
	input      [3:0] SNA_VSW,

	output reg [7:0] hcc,
	output reg [4:0] line,
	output reg [6:0] row,
	output reg       in_adj,

	output reg       VSYNC,
	output reg       vs_active,
	output           FIELD,
	output reg       FRAME_FIELD,
	output reg [3:0] vs_elapsed,

	output reg [13:0] MA,
	output           CURSOR,

	// Output-stage terms.
	output reg [3:0] hsc,
	output reg       HSYNC,
	output           DE,
	output     [4:0] address_ra
);

// Stored operands use the snapshot byte layout, R0 in the low byte.
wire [7:0] R0_h_total      = regs[ 0 +: 8];
wire [7:0] R1_h_displayed  = regs[ 8 +: 8];
wire [7:0] R2_h_sync_pos   = regs[16 +: 8];
wire [3:0] R3_h_sync_width = regs[24 +: 4];
wire [3:0] R3_v_sync_width = regs[28 +: 4];
wire [6:0] R4_v_total      = regs[32 +: 7];
wire [4:0] R5_v_total_adj  = regs[40 +: 5];
wire [6:0] R6_v_displayed  = regs[48 +: 7];
wire [6:0] R7_v_sync_pos   = regs[56 +: 7];
wire [1:0] R8_interlace    = regs[64 +: 2];
wire [1:0] R8_skew         = regs[68 +: 2];
wire [4:0] R9_v_max_line   = regs[72 +: 5];
wire [4:0] cursor_start    = regs[80 +: 5];
wire [4:0] cursor_end      = regs[88 +: 5];
wire [13:0] start_addr     = {regs[96 +: 6], regs[104 +: 8]};
wire [13:0] cursor_addr    = {regs[112 +: 6], regs[120 +: 8]};

// MODEL LIMIT [CRTC-SNA-LATCHES]: seed display from the loaded position
// and registers. V3 has no address history, so both pointers start at R12/13.
wire [6:0] SNA_R7 = SNA_REGS[56 +: 7];
wire [4:0] SNA_R9 = SNA_REGS[72 +: 5];
wire [13:0] sna_start = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
wire sna_ivm = &SNA_REGS[64 +: 2];
wire sna_hde = SNA_HCC < SNA_REGS[8 +: 8];
wire sna_vde = !SNA_ADJ && SNA_ROW < SNA_REGS[48 +: 7];

// A type 0 line restored with R8=3 is already doubled (ACCC §19.8.1 p.220). V3
// does not hold the field. With odd R9 a row whose ParityC9 is 1 ends at
// C9=R9/2 (§19.5.2 p.207 table), so a later raster has ParityC9=0. ParityFrame
// is then C4.0, and ParityR6 its inverse once C4 has reached R6. Any other
// raster fits both fields, and both parities restart even.
wire sna_stretch = sna_ivm && SNA_R9[0] && !SNA_ADJ && (SNA_LINE > {1'b0, SNA_R9[4:1]});
wire sna_pf = sna_stretch && SNA_ROW[0];
wire sna_pr6 = sna_stretch && (SNA_ROW[0] == sna_vde);
wire sna_parity = SNA_V3 ? sna_pf ^ (SNA_ROW[0] && SNA_R9[0])
                         : parity_frame ^ (row[0] && SNA_R9[0]);

// HARDWARE VERIFIED [C0-R4-STORE]: on CRTC 0 the counts of SHAKER 03FB change
// one character earlier than if R4 were stored when the strobe starts.
// MODEL LIMIT [C0-R4-STORE]: the write is stored once, at the end of the
// strobe. The last-line comparison can also sample the data before that, once
// the board no longer holds the write (ACCC §12.2 pp.94-95). The adjustment
// comparison keeps its inclusive window (§11.2.2 pp.82-83).
// Any SNA_LOAD cancels the pending transfer so release cannot overwrite R4.
wire r4_strobe = enabled[4] || held[4];
reg r4_strobe_d;
always @(posedge CLOCK) begin
	r4_strobe_d <= r4_strobe && !SNA_LOAD;
	if (r4_strobe) r4_data <= DI[6:0];
end

wire r4_release = r4_strobe_d && !r4_strobe;
wire r4_data_pending = r4_strobe_d && enabled[4] && !SNA_LOAD;

// French ACCC §§14.5.4,14.7.1 pp.140–143. The incoming character
// sees both horizontal comparisons before the repeated ENABLE store.
// HARDWARE VERIFIED [CRTC-R2-HELD-WRITE]: moving R2 away can cancel the pulse.
// Store R3 atomically. The vertical counter still sees the old byte on this edge.
// MODEL LIMIT [CRTC-HS-WINDOW]: held R3l also changes an old terminal.
// HARDWARE VERIFIED [C0-PROBE-6]: it cannot save a pulse whose old width
// ends on C0=R2. That pulse falls and a new one starts (§15.3.3 p.151).
// MODEL LIMIT [C0-R3-RESTART]: only there, R3 waits for the repeated store.
wire [7:0] hcc_next = hcc == R0_h_total ? 8'd0 : hcc + 8'd1;
wire hs_collision = HSYNC && hsc + 4'd1 == R3_h_sync_width && hcc_next == R2_h_sync_pos;
always @* begin
	store = enabled;
	if (CLKEN) begin
		store[2] = enabled[2] || held[2];
		store[3] = enabled[3] || (held[3] && !hs_collision);
	end
	store[4] = r4_release;
	if (SNA_LOAD) store = 16'd0;
end

// HD6845S, French ACCC §§19.5.2,19.8.1 pp.206–208,220–225.
// HARDWARE VERIFIED [C0-IVM-MODE-LATCH] W8 at zero already affects the first word.
// parity_frame belongs to this frame. Landing on R6 outside origin
// picks the next parity in parity_r6 regardless of R8. That choice
// also qualifies the added line.
reg parity_frame, parity_r6, line_ivm, line_parity, stretch;
wire [1:0] mode = store[8] ? DI[1:0] : R8_interlace;
wire [4:0] limit = store[9] ? DI[4:0] : R9_v_max_line;
wire ivm = &mode;
// HARDWARE VERIFIED [C0-IVM-PARITY-SEED] Odd R9 inverts the parity of
// odd rows. Each line forms its parity with its mode at C0=0, so W9 at
// C0=12 no longer changes the line.
// MODEL LIMIT [C0-IVM-PARITY-SEED] Sampling ends with C0=0, and the one
// sample serves the address and the limit. The pins follow the stored R9
// between clocks, without exposing unclocked bus data.
wire raster_parity = hcc == 0 ? parity_frame ^ (row[0] && limit[0]) : line_parity;
wire pin_parity = hcc == 0 ? parity_frame ^ (row[0] && R9_v_max_line[0]) : line_parity;
wire doubled = hcc == 0 ? ivm : line_ivm;
wire [4:0] raster = doubled ? {line[3:0], raster_parity} : line;
wire exact = raster == (ivm ? {limit[4:1], raster_parity} : limit);
wire defer = ivm && limit[0] && !raster_parity;
// MODEL LIMIT [C0-IVM-ODD-R9-EXIT] Only a real match earns the extra raster.
// It ends the row even if R8 or R9 changes on it. On exit the doubled
// address stays to the end of the line and meets the plain R9 (p.221).
wire raster_match = stretch || (exact && !defer);
assign address_ra = (hcc == 0 ? &R8_interlace : line_ivm) ?
                    {line[3:0], pin_parity} : line;

// French ACCC §§10.3.1.2,11.2.2,11.3.1,12.2 pp.76–77,82–83,87,94–95.
// HARDWARE VERIFIED [C0-LAST-LINE-R4] Either opening character can arm adjustment.
// MODEL LIMIT [C0-R4-STORE] Only the opening pair can see unreleased W4.
reg armed, pair_at_one, previous_match, stop;
wire opening = hcc < 2;
wire [6:0] last_row = r4_release ? r4_data : (opening && r4_data_pending) ? DI[6:0] : R4_v_total;
wire equal4 = row == last_row;
wire pair_match = equal4 && raster_match;
// HARDWARE VERIFIED [C0-PROBE-6] In an even frame with even R9 and C9=R9+1,
// R8=3 landing on C0=1 of a last row arms adjustment but does not reset C9.
// MODEL LIMIT [C0-IVM-ODD-R9-ENTRY] In IVM, arming ignores bit 0 of an even
// R9. The bits differ only on that entry: C9 is raw, against live parity.
wire even_match = ivm && !limit[0] && raster[4:1] == limit[4:1];
wire arm = (hcc != 0 && armed) || (opening && equal4 && (raster_match || even_match));
wire running = in_adj || arm;
wire selected = !running || equal4;
wire [4:0] increment = line + 5'd1;
wire [4:0] next_raster = selected && raster_match ? 5'd0 : increment;

// HARDWARE VERIFIED [C0-LINE-END-COMPARE] Restoring R5 cannot undo a hit.
// MODEL LIMIT [C0-ADJ-R5-CANCEL] At h=2 compare the candidate from h=1,
// then the live next raster through the last character. C9 itself stays live.
wire [4:0] adjust = store[5] ? DI[4:0] : R5_v_total_adj;
wire [4:0] candidate = hcc == 2 ? (pair_at_one ? 5'd0 : increment) : next_raster;
wire hit = (hcc != 0 && stop) || (!opening && running && candidate == adjust);
// HARDWARE VERIFIED [C0-R9-TERMINAL-R4] C4 alone remembers the previous match.
// MODEL LIMIT [CRTC-SNA-LATCHES] A register-only load still steps, but
// replacing the bank invalidates the preceding match. V3 replaces C4.
wire step_row = selected && (raster_match || (!opening && previous_match && !SNA_LOAD));

// At R0=0 only the first repeated zero can advance C4. C9 and MA
// stay put until C0 can move again (French §13.2.6 p.110).
// MODEL LIMIT [C0-R0-WIDENING] Widening 1 at h=1 can leave a C4 carry
// without a line end. Held R0 waits for ENABLE (§§13.6.1,13.7.2 pp.124,126–128).
reg frozen, widen, single_line;
wire widen_now = store[0] && hcc == 1 && R0_h_total == 1 && DI > 1 &&
                 !in_adj && adjust == 0 && mode == 0 && (armed || line == limit);
wire r0_frozen = hcc == 0 && R0_h_total == 0;
wire line_new = hcc == R0_h_total && hcc != 0;
wire freeze_step = r0_frozen && !frozen && !in_adj && line == limit;
wire carry = freeze_step || widen;

// French ACCC §§11.9,19.6.1 pp.93,217. Completion can precede origin.
// HARDWARE VERIFIED [C0-ADD-LINE-DECISION] R8 can still remove the line at h=50.
// IVM with odd R9 adds no line if R4 is even. Rows then differ by one line in
// turn, so an odd number of rows already sets the two fields one line apart.
// MODEL LIMIT [C0-ADD-LINE-DECISION] Sample live R4, R8 and R9 at completion.
// The added line has its own unconditional end.
// At R0=1 the last line ends before C0=2 can cancel adjustment.
// single_line ends adjustment after one line if R5 stays zero
// (§13.2.5 p.109). V3 cannot distinguish this from ordinary adjustment.
reg added;
wire complete = added || hit || (single_line && adjust == 0) ||
                (in_adj && opening && next_raster == adjust);
wire add_line = complete && !added && mode[0] && parity_r6 &&
                !(ivm && limit[0] && !last_row[0]);
wire frame_new_w = line_new && complete && !add_line;
wire row_new = line_new && (step_row || frame_new_w);
wire [6:0] row_next = frame_new_w ? 7'd0 : row + 7'd1;
wire [4:0] line_next = frame_new_w ? 5'd0 : next_raster;
wire row_r6_landing = (row_new || carry) && row_next == R6_v_displayed;

// French §§17.4.1,19.8.1,20.3.1 pp.184,220–221,242. Completion
// reloads both pointers from the old base, even before an added line.
// VMA' can capture MA outside paper. Forward a save at the wrap itself.
reg [13:0] saved_ma;
wire save_ma = hcc == R1_h_displayed && raster_match;
always @(posedge CLOCK) begin
	if (SNA_LOAD && SNA_V3) begin
		saved_ma <= sna_start;
		MA <= sna_start;
	end else if (CLKEN) begin
		if (line_new && complete) begin
			saved_ma <= start_addr;
			MA <= start_addr;
		end else begin
			if (save_ma) saved_ma <= MA;
			if (line_new) MA <= save_ma ? MA : saved_ma;
			else if (!r0_frozen) MA <= MA + 14'd1;
		end
	end
end

// MODEL LIMIT [CRTC-SNA-LATCHES] V3 has no comparison history. Rebuild
// ordinary opening samples on the clock after load, before the first tick.
reg restored;
always @(posedge CLOCK) begin
	restored <= nRESET && SNA_LOAD && SNA_V3;
	if (!nRESET || SNA_LOAD) begin
		widen <= 0;
		armed <= 0;
		pair_at_one <= 0;
		previous_match <= 0;
		stop <= 0;
		frozen <= 0;
	end else if (restored) begin
		armed <= hcc != 0 && pair_match;
		pair_at_one <= hcc == 2 && pair_match;
		previous_match <= hcc != 0 && raster_match;
		stop <= hcc >= 3 && (in_adj || pair_match) && next_raster == adjust;
		frozen <= r0_frozen;
	end else if (CLKEN) begin
		widen <= 0;
		frozen <= r0_frozen;
		// At zero none of these four samples is read. Only h=2 uses the pair.
		// A widening carry skips zero and must discard the old row here.
		armed <= !widen && arm;
		pair_at_one <= !widen && pair_match;
		previous_match <= !widen && raster_match;
		stop <= hit;
	end else if (widen_now) widen <= 1;
end

always @(posedge CLOCK) begin
	if (!nRESET) begin
		hcc <= 0;
		row <= 0;
		line <= 0;
		in_adj <= 0;
		parity_frame <= 0;
		parity_r6 <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		hcc <= SNA_HCC;
		row <= SNA_ROW;
		line <= SNA_LINE;
		in_adj <= SNA_ADJ;
		parity_frame <= sna_pf;
		parity_r6 <= sna_pr6;
	end else if (CLKEN) begin
		hcc <= hcc_next;
		if (row_new || carry) row <= row_next;
		if (line_new) begin
			line <= line_next;
			in_adj <= !frame_new_w && (running || add_line);
		end else if ((freeze_step && equal4) || (widen && armed)) in_adj <= 1;
		// HARDWARE VERIFIED [C0-R6-PARITY-ROW] A row-only carry also samples R6.
		if (frame_new_w) parity_frame <= parity_r6;
		else if (row_r6_landing) parity_r6 <= !parity_frame;
	end
	if (!nRESET || SNA_LOAD) begin
		line_ivm <= nRESET && sna_ivm;
		line_parity <= nRESET && sna_parity;
		stretch <= nRESET && SNA_V3 && sna_stretch;
		single_line <= 0;
		added <= 0;
	end else if (CLKEN) begin
		if (hcc == 0) begin
			line_ivm <= ivm;
			line_parity <= raster_parity;
		end
		if (line_new) begin
			stretch <= !frame_new_w && !stretch && exact && defer;
			single_line <= !frame_new_w && hcc == 1 && !in_adj && pair_match && adjust == 0;
			added <= add_line;
		end
	end
end

// MODEL LIMIT [CRTC-FIELD] FIELD follows IVM immediately. ASCAL needs
// the even-high tag of the incoming frame to survive mode writes and the
// additional line (FR §19.7 p.219 for sync parity, ascal-field-test for polarity).
wire incoming_odd = (CLKEN && frame_new_w) ? parity_r6 : parity_frame;
assign FIELD = (&R8_interlace) && !parity_frame;
always @(posedge CLOCK) begin
	if (!nRESET || (SNA_LOAD && SNA_V3)) FRAME_FIELD <= 0;
	else if (CLKEN && frame_new_w) FRAME_FIELD <= (&R8_interlace) && !incoming_odd;
end

// HD6845S, French ACCC §§13.2.2,16.3–4 pp.107,169–170.
// HARDWARE VERIFIED [C0-VSYNC-ROW-REARM]: a new row can immediately
// match after a block. MODEL LIMIT [C0-VSYNC-ROW-REARM]: apply that
// order to every C4 change. Row-only carries reopen without a line tick.
reg vs_allow;
wire seam = CLKEN && line_new;
wire entry = CLKEN && row_new;
wire changed = CLKEN && ((row_new && row_next != row) ||
                         carry);
wire [6:0] vs_target = store[7] ? DI[6:0] : R7_v_sync_pos;
wire unequal = (row_new ? row_next : row) != vs_target;
wire rearm = changed || (seam && line_next == 0 && unequal) ||
             (store[7] && vs_active && row != vs_target);

// MODEL LIMIT [C0-R7-ROW-END]: suppress the departing comparison only
// where C4 changes at this line end. A coincident write feeds the landing.
wire landing = entry && row_next == vs_target;
wire jit = store[7] && row == vs_target && !(row_new && row_next != row);
wire match = landing || jit;

// HARDWARE VERIFIED [C0-VSYNC-SHORT-LINE]: a short predecessor consumes
// the match even when the pin would be delayed. A write cannot prolong VS.
// MODEL LIMIT [C0-VSYNC-WIDTH]: only whole lines clock the live R3h
// comparison (FR §14.2 p.133). A missed deadline waits for wrap.
reg partial;
wire whole = vs_active && !partial;
wire expires = seam && whole && vs_elapsed == R3_v_sync_width - 4'd1;
wire launch = (vs_allow || changed) && hcc >= 2 &&
              ((landing && (!vs_active || expires)) || (jit && !vs_active));
wire next_active = launch || (vs_active && !expires);

// HARDWARE VERIFIED [C0-VSYNC-PIN-DELAY]: the delayed pin skips the
// partial line after W7 (FR §§16.5.1,19.5.2,19.7.2 pp.173,206–208,219).
// MODEL LIMIT [C0-VSYNC-PIN-DELAY] Frame, R7 and R9 parity at launch
// qualify the delayed taps. Both sample the preceding whole-line level.
// Even interlace uses the midpoint, entering C0=floor((R0+1)/2) for
// nonzero R0. Odd IVM with odd R7 and R9 uses line end. A mid-line
// start on line n thus appears midway through n+1 or at the start of n+2.
// MODEL LIMIT [C0-R7-JIT] The direct tap takes the new level at CLKEN.
// Live R8 selects the tap for both edges, including on IVM exit
// (FR §§16.2.1,16.4.1.1 pp.161–162,170).
reg even_start, odd_row;
reg direct_tap, half_tap, late_tap;
wire [8:0] vs_length = {1'b0, R0_h_total} + 9'd1;
wire pin_source = (R8_interlace[0] && even_start) ? half_tap :
                  ((&R8_interlace) && odd_row) ? late_tap : direct_tap;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		vs_allow <= 1;
		vs_active <= 0;
		vs_elapsed <= 0;
		partial <= 0;
		even_start <= 0;
		odd_row <= 0;
		direct_tap <= 0;
		half_tap <= 0;
		late_tap <= 0;
		VSYNC <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		// MODEL LIMIT [CRTC-SNA-LATCHES]: an ordinary equal landing
		// has consumed its match even if blocked or already expired.
		vs_allow <= SNA_ROW != SNA_R7;
		vs_active <= SNA_VS;
		vs_elapsed <= SNA_VSW;
		partial <= 0;
		even_start <= !sna_pf;
		odd_row <= 0;
		direct_tap <= SNA_VS;
		half_tap <= SNA_VS_PIN;
		late_tap <= SNA_VS_PIN;
		VSYNC <= SNA_VS_PIN;
	end else begin
		vs_allow <= (vs_allow || rearm) && !match;
		vs_active <= next_active;
		if (launch) begin
			vs_elapsed <= 0;
			even_start <= !incoming_odd;
			odd_row <= incoming_odd && vs_target[0] && limit[0];
		end else if (seam && whole && !expires)
			vs_elapsed <= vs_elapsed + 4'd1;

		if (seam || SNA_LOAD) partial <= 0;
		else if (launch) partial <= 1;
		if (CLKEN || SNA_LOAD) direct_tap <= next_active;
		if (CLKEN && R0_h_total != 0 && hcc_next == vs_length[8:1]) half_tap <= whole;
		if (seam) late_tap <= whole;
		VSYNC <= pin_source;
	end
end

// HD6845S, French ACCC §§14.5–7 pp.136–143 and §15.3 pp.150–151.
// C3 counts across a line end. A limit behind it waits for wrap, even zero.
// MODEL LIMIT [C0-R3-JIT]: sample at +1 and reopen comparison at +17.
// MODEL LIMIT [C0-R3-RESTART]: a new limit can reopen a terminal
// match in the same character without resetting C3.
// MODEL LIMIT [CRTC-HS-WINDOW]: reset release can sample C0=0
// on CLKEN itself, before the first increment.
reg [4:0] hs_age;
wire hs_start = hcc == R2_h_sync_pos && R3_h_sync_width != 0;
wire hs_end = hsc == R3_h_sync_width;
wire hs_sample = hs_age == 0 || hs_age[4];

always @(posedge CLOCK) begin
	if (!nRESET) begin
		hs_age <= 0;
		hsc <= 0;
		HSYNC <= 0;
	end else if (SNA_LOAD && SNA_V3) begin
		hs_age <= 0;
		hsc <= SNA_HSC;
		HSYNC <= SNA_HS;
	end else begin
		if (CLKEN) begin
			hs_age <= 0;
			hsc <= HSYNC ? hsc + 1'd1 : 4'd0;
		end else if (!hs_age[4]) hs_age <= hs_age + 1'd1;

		if (!SNA_LOAD && hs_sample) HSYNC <= !hs_end && (HSYNC || hs_start);
	end
end

// French ACCC §§17.1–6 pp.177–188. Only an actual wrap opens H.
// Closing on the incoming R1 comparison wins over that opening.
reg hde;
always @(posedge CLOCK) begin
	if (!nRESET) hde <= 0;
	else if (SNA_LOAD && SNA_V3) hde <= sna_hde;
	else if (CLKEN && hcc_next == R1_h_displayed) hde <= 0;
	else if (CLKEN && line_new) hde <= 1;
	else if (store[1] && hcc == DI) hde <= 0;
end

// French §§18.1,18.2.2,18.3.2 pp.189,191. HARDWARE VERIFIED [C0-R6-CHAR]
// An R6 write changes paper from the character after the write.
// MODEL LIMIT [C0-R6-CHAR] Sample R6 as C0 advances. The outgoing character
// catches a write on the last one of a row, the incoming one a new row.
// A held write has not reached the bank. Parity still samples stored R6 only.
wire [6:0] displayed = store[6] ? DI[6:0] : R6_v_displayed;
wire [6:0] row_in = (row_new || carry) ? row_next : row;
wire [4:0] line_in = line_new ? line_next : line;
wire first_raster = row == 0 && line == 0;
wire first_raster_in = row_in == 0 && line_in == 0;
// MODEL LIMIT [C0-R6-WRITE-APERTURE] On the first raster only R1
// makes the conflict definitive, including a match written there.
wire close_out = row == displayed && (!first_raster || hcc == R1_h_displayed);
wire close_in = row_in == displayed && (!first_raster_in || hcc_next == R1_h_displayed);
// HARDWARE VERIFIED [C0-R6-ZERO-BYTES] SHAKER pages AP 009C/D/F and
// B7 01BC show border on the even byte and paper on the odd.
reg vde, zero_mask;
// MODEL LIMIT [C0-R6-FROZEN-BORDER] A positive restore before
// thaw keeps the border until origin. Thaw first resumes alternation.
wire frozen_close = r0_frozen && zero_mask && displayed != 0;
always @(posedge CLOCK) begin
	if (!nRESET) vde <= 0;
	else if (SNA_LOAD && SNA_V3) vde <= sna_vde;
	else if (CLKEN)
		vde <= (frame_new_w || (vde && !close_out && !frozen_close)) && !close_in;

	if (!nRESET || SNA_LOAD) zero_mask <= 0;
	else if (CLKEN) zero_mask <= first_raster_in && displayed == 0;
end

// The Gate Array fetches the odd byte after nCLKEN.
reg late_byte;
always @(posedge CLOCK) begin
	if (!nRESET || (SNA_LOAD && SNA_V3)) late_byte <= 0;
	else if (CLKEN || nCLKEN) late_byte <= nCLKEN;
end

// MODEL LIMIT [C0-R6-ROW-DISPLAY] CURSOR uses the same vertical
// permission, before either byte mask and skew (connector, §22 p.250).
wire cursor_enable = hde && vde;
// French §§17.6.2,19.2.4 pp.188,196. The substituted border masks
// the terminal odd byte.
// HARDWARE VERIFIED [C0-R6-SKEW] Skew 1 and 2 suppress the R6=0 stripes.
// MODEL LIMIT [C0-R6-SKEW] Each skew tap samples the outgoing odd byte.
wire odd_border = hcc == R0_h_total && R1_h_displayed > R0_h_total;
wire raw_de = cursor_enable && !(late_byte ? odd_border : zero_mask);
reg [1:0] skew;
always @(posedge CLOCK) begin
	if (SNA_LOAD && SNA_V3) skew <= {2{sna_hde && sna_vde}};
	else if (CLKEN) skew <= {skew[0], raw_de};
end
wire [3:0] taps = {1'b0, skew, raw_de};
assign DE = taps[R8_skew];

// French §22 p.250. MODEL LIMIT [CRTC-CURSOR] Sample raw C9 before
// the edge. Start wins a tie. Byte masks and skew affect DE alone.
reg cursor_window;
always @(posedge CLOCK) begin
	if (!nRESET || (SNA_LOAD && SNA_V3)) cursor_window <= 0;
	else if (CLKEN) begin
		if (line == cursor_start) cursor_window <= 1;
		else if (line == cursor_end) cursor_window <= 0;
	end
end
assign CURSOR = cursor_enable && cursor_window && MA == cursor_addr;

// French §§21.2–3 pp.245–247. No light pen is attached.
always @(*) begin
	if (!RS) DO = 8'hff;
	else case (addr)
		12: DO = {2'b00, start_addr[13:8]};
		13: DO = start_addr[7:0];
		14: DO = {2'b00, cursor_addr[13:8]};
		15: DO = cursor_addr[7:0];
		default: DO = 0;
	endcase
end

endmodule
