//============================================================================
//  Motorola MC6845 (Amstrad CPC CRTC type 2)
//  Copyright (C) 2018 Sorgelig
//
//  This program is free software; you can redistribute it and/or modify it
//  under the terms of the GNU General Public License as published by the Free
//  Software Foundation; either version 2 of the License, or (at your option)
//  any later version.
//
//  This program is distributed in the hope that it will be useful, but WITHOUT
//  ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
//  FITNESS FOR A PARTICULAR PURPOSE.  See the GNU General Public License for
//  more details.
//
//  You should have received a copy of the GNU General Public License along
//  with this program; if not, write to the Free Software Foundation, Inc.,
//  51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
//============================================================================

//============================================================================
//  ACCURACY REFERENCE
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//
//  The counter, sync, and video-pointer behaviour of this module follows The
//  Amstrad CPC CRTC Compendium v1.11 (French), Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual rules
//  cite their ACCC section at the point of implementation.
//============================================================================

// Progressive timing, IVM addressing, MID-VSYNC and interlace extra
// lines. The stock odd-origin write aperture, cursor output and
// sub-character R0/R2/R3 and VSYNC timing need qualification.
module crtc_type2 (
	input            CLOCK,
	input            CLKEN,
	input            nRESET,
	input            ENABLE,
	// A CPU write whose strobe began before CLKEN and is held off ENABLE
	// until the clock after it (rtl/Amstrad_motherboard.v crtc_wr_deferred).
	input            WRITE_HELD,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	// SNA v3 replaces the character tick with its post-edge state (sna_apply).
	input            SNA_LOAD, SNA_V3, SNA_EXT_VALID,
	input      [4:0] SNA_ADDR,
	input    [143:0] SNA_REGS,
	input      [7:0] SNA_HCC,
	input      [6:0] SNA_ROW,
	input      [4:0] SNA_LINE, SNA_VTA,
	input      [3:0] SNA_HSC, SNA_VSW,
	input            SNA_VS, SNA_HS, SNA_ADJ,
	input     [95:0] SNA_EXT,
	output     [4:0] SNAP_ADDR,
	output   [127:0] SNAP_REGS,
	output     [7:0] SNAP_HCC,
	output     [6:0] SNAP_ROW,
	output     [4:0] SNAP_LINE, SNAP_C5,
	output     [3:0] SNAP_HSC, SNAP_VSW_ELAPSED,
	output           SNAP_VSYNC_R, SNAP_HSYNC, SNAP_IN_ADJ,
	output    [95:0] SNAP_EXT,
	output     [7:0] DO,
	output reg       HSYNC,
	output reg       VSYNC,
	output           DE,
	output    [13:0] MA,
	output     [4:0] RA
);

reg [4:0] selected;
reg [7:0] h_total, h_displayed, h_sync_pos;
reg [3:0] h_sync_width;
reg [6:0] v_total, v_displayed, v_sync_pos;
reg [4:0] v_adjust, max_raster;
reg [1:0] interlace_mode;
wire ivm_mode = &interlace_mode;
reg [13:0] start_addr;
reg [5:0] cursor_addr_high;
reg [7:0] cursor_addr_low;

// FR §21.2.2 p.245 maps R14/15 and §28.1.9 p.293 omits them.
// Provisionally follow the readback measured on AmSpirit Lite 1.18.3.
// FR §21.3.2 p.247: no status driver; FF is neutral on the wired-AND bus.
wire read_data = ENABLE && !nCS && R_nW && RS;
assign DO = !read_data ? 8'hff :
            selected == 5'd14 ? {2'b00, cursor_addr_high} :
            selected == 5'd15 ? cursor_addr_low : 8'h00;

wire [13:0] sna_start_addr = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
wire sna_seed = SNA_LOAD && SNA_V3;
wire write_selected = ENABLE && !nCS && !R_nW && RS;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		selected <= 0;
		h_total <= 0;
		h_displayed <= 0;
		h_sync_pos <= 0;
		h_sync_width <= 0;
		v_total <= 0;
		v_displayed <= 0;
		v_sync_pos <= 0;
		v_adjust <= 0;
		max_raster <= 0;
		interlace_mode <= 0;
		start_addr <= 0;
		cursor_addr_high <= 0;
		cursor_addr_low <= 0;
	end else if (SNA_LOAD) begin
		selected <= SNA_ADDR;
		h_total <= SNA_REGS[0 +: 8];
		h_displayed <= SNA_REGS[8 +: 8];
		h_sync_pos <= SNA_REGS[16 +: 8];
		h_sync_width <= SNA_REGS[24 +: 4];
		v_total <= SNA_REGS[32 +: 7];
		v_adjust <= SNA_REGS[40 +: 5];
		v_displayed <= SNA_REGS[48 +: 7];
		v_sync_pos <= SNA_REGS[56 +: 7];
		interlace_mode <= SNA_REGS[64 +: 2];
		max_raster <= SNA_REGS[72 +: 5];
		start_addr <= sna_start_addr;
		cursor_addr_high <= SNA_REGS[112 +: 6];
		cursor_addr_low <= SNA_REGS[120 +: 8];
	end else if (ENABLE && !nCS && !R_nW) begin
		if (!RS) selected <= DI[4:0];
		else case (selected)
			5'd0: h_total <= DI;
			5'd1: h_displayed <= DI;
			5'd2: h_sync_pos <= DI;
			5'd3: h_sync_width <= DI[3:0];
			5'd4: v_total <= DI[6:0];
			5'd5: v_adjust <= DI[4:0];
			5'd6: v_displayed <= DI[6:0];
			5'd7: v_sync_pos <= DI[6:0];
			5'd8: interlace_mode <= DI[1:0];
			5'd9: max_raster <= DI[4:0];
			5'd12: start_addr[13:8] <= DI[5:0];
			5'd13: start_addr[7:0] <= DI;
			5'd14: cursor_addr_high <= DI[5:0];
			5'd15: cursor_addr_low <= DI;
			default: ;
		endcase
	end
end

reg [7:0] hcc;
reg [6:0] row;
reg [4:0] raster;
reg [3:0] ivm_raster;
reg frame_odd, next_frame_odd;
reg [4:0] adjustment;
reg in_adjustment;
reg interlace_extra, first_frame_line, odd_origin_ivm;
reg [13:0] line_addr, next_line_addr;
reg [13:0] video_addr;
reg last_line, previous_last_line, last_line_enabled;
reg at_line_opening, opening_raster_match;
reg [3:0] hsc, vsc;
// Internal HSYNC state, updated at the character edge like the counters.
// The HSYNC pin follows it one clock later (end of module).
reg hsync_state;
reg hsync_released;
reg vsync_counting, vsync_matched;
reg vsync_mid_pending;
reg horizontal_display, vertical_display;

wire line_end = hcc == h_total;
wire [7:0] next_hcc = line_end ? 8'd0 : hcc + 8'd1;
wire raster_end = raster == max_raster;
// FR §11.3.1 p.87: C5 can wrap during an active adjustment when
// software moves R5 below C5+1. Zero is a counter value in that state.
wire [4:0] next_adjustment = adjustment + 5'd1;
wire ordinary_frame_end = in_adjustment ? next_adjustment == v_adjust :
                          last_line && v_adjust == 0;
// FR §19.6.3 p.218: entering IVM on the first line of an odd
// frame repeats the origin with the current parity and line address.
// The stock ordering at a coincident C0 rollover or R6=0 is unmeasured.
wire r8_write = write_selected && selected == 5'd8;
wire ivm_at_boundary = r8_write ? (&DI[1:0]) : ivm_mode;
wire enter_odd_origin_ivm = first_frame_line && frame_odd &&
                            r8_write && !ivm_mode && ivm_at_boundary;
wire repeat_odd_origin = (odd_origin_ivm || enter_odd_origin_ivm) && ivm_at_boundary;
// FR §19.6.3 pp.217–218: ParitéR6 selects an extra line after R5.
// Clearing Interlace during that line releases ordinary C4/C9 counting.
wire add_interlace_line = !repeat_odd_origin && !interlace_extra && ordinary_frame_end &&
                          interlace_mode[0] && next_frame_odd;
wire frame_end = !repeat_odd_origin && (interlace_extra ? interlace_mode[0] :
                 ordinary_frame_end && !add_interlace_line);
wire restart_origin = frame_end || repeat_odd_origin;
wire [6:0] next_row = restart_origin ? 7'd0 : row + {6'd0, raster_end};
wire [4:0] next_raster = restart_origin || raster_end ? 5'd0 : raster + 5'd1;
// FR §19.8.3 pp.227–228: C9.IVM runs in every R8 mode, resetting
// at C9=R9/2 and at the row end. C4 still uses the ordinary comparator.
wire [3:0] ivm_limit = max_raster[4:1];
wire ivm_raster_reset = restart_origin || raster_end || raster == {1'b0, ivm_limit};
wire [3:0] next_ivm_raster = ivm_raster_reset ? 4'd0 : ivm_raster + 4'd1;
// The address transfer compares C9.IVM without parity. With even R9
// the row ends before that counter reaches its limit on the second half.
wire address_raster_end = ivm_mode ? ivm_raster == ivm_limit : raster_end;
wire next_address_raster_end = ivm_mode ? next_ivm_raster == ivm_limit :
                              next_raster == max_raster;
wire display_end = next_hcc == h_displayed;
// FR §17.4.3 p.186: R1=0 compares before last-line evaluation.
// On entry to a frame, only the AND half of the pointer reload runs.
wire [13:0] line_addr_on_wrap =
	repeat_odd_origin ? line_addr :
	frame_end && h_displayed == 0 ? next_line_addr & start_addr :
	frame_end || address_raster_end ? next_line_addr : line_addr;
// FR §17.1 p.178: VMA runs through every character, even if a late
// R0 write forces C0 to overflow without starting a new line.
wire [13:0] next_video_addr = video_addr + 14'd1;

// FR ACCC v1.11 §14.7.1 p.143: an R2 update by OUTI (in its 5th us) that
// makes R2 equal to C0 behaves as if R2 had been programmed before C0=R2;
// §14.9 p.146 draws it on the R2-NJIT timeline for CRTC2. The OUTI strobe
// begins before CLKEN and is held to the following clock (FR §4.4.4
// Diagram B p.31), so its data already takes part in this edge's compare.
// The started pulse then excludes the R2.JIT path (crtc2-mode-split-test).
// MODEL LIMIT (B26): every write whose strobe starts before CLKEN is held:
// OUTI/OUTD/OTIR/OTDR and OUT (n),A share that strobe phase (FR §4.4.4
// Diagrams A p.30 and B p.31); OUT (C),r is held only with the no_wait
// speed option. The ACCC states the rule for OUTI only. A held write that
// moves R2 away from the incoming C0 cancels that pulse, an inferred
// consequence the ACCC does not state. The silicon aperture is unmeasured.
wire held_r2_write = WRITE_HELD && !nCS && !R_nW && RS && selected == 5'd2;
wire [7:0] r2_compare = held_r2_write ? DI : h_sync_pos;
// FR §14.6 p.142: counting from zero wraps back to zero after 16
// characters. The running comparator also sees later R3 writes.
wire hsync_start = next_hcc == r2_compare;
// FR §15.3.1–2 p.150: an R2 match on the end edge keeps the
// same pulse active while the width counter rolls over.
wire hsync_end = hsync_state && hsc + 4'd1 == h_sync_width && !hsync_start;
wire hsync_next = hsync_end ? 1'b0 : hsync_state || hsync_start;

// R2.JIT, FR §14.7.1 pp.143–144: an OUT(C),r8 that makes R2 equal to the
// current C0 still starts HSYNC, 4 Pixel-M2 later than when R2 was written
// before C0 reached it (also FR §9.3.4.1 p.54). R3 is then counted as usual
// from C0=R2, so the release character is unchanged. The strobe is a level:
// only its first clock compares, and the chance expires with that C0.
// MODEL LIMIT (B26): the production OUT(C),r strobe begins 9 of 64 clocks
// into the character (crtc2-board-test fixture), so seven clocks place the
// pin 16 clocks (4 Pixel-M2) after this module's ordinary onset, which
// follows the character edge by one clock (crtc2-mode-split-test). Neither
// onset is optically qualified on CRTC2. An OUTI R2 write on C0=R2 never
// reaches this path: its held strobe starts HSYNC at the edge (above).
reg r2_write_held;
wire r2_write_level = write_selected && selected == 5'd2;
wire r2_jit_write = r2_write_level && !r2_write_held && !CLKEN && !hsync_state &&
                    DI == hcc && DI != h_sync_pos;
reg r2_jit_pending;
reg [2:0] r2_jit_count;
always @(posedge CLOCK)
	r2_write_held <= nRESET && !SNA_LOAD && r2_write_level;

// FR §12.4.1 pp.97–99: both vertical matches arm the current last line.
// The last HSYNC character supplies the previous-match memory.
wire [6:0] compare_r4 = write_selected && selected == 5'd4 ? DI[6:0] : v_total;
wire [4:0] compare_r9 = write_selected && selected == 5'd9 ? DI[4:0] : max_raster;
wire last_line_match = row == compare_r4 && raster == compare_r9;
// A CPU data strobe can remain active into the next character. The
// opening rule applies to one write, at its first enabled clock.
reg timing_write_held;
wire timing_write_level = write_selected && (selected == 5'd4 || selected == 5'd9);
wire timing_write = timing_write_level && !timing_write_held;
always @(posedge CLOCK)
	timing_write_held <= nRESET && !SNA_LOAD && timing_write_level;

// FR §16.4.3 p.171: a match during HSYNC consumes the same 16-line
// interval as a visible VSYNC. Remember the region until C4 leaves R7.
wire [6:0] compare_r7 = write_selected && selected == 5'd7 ? DI[6:0] : v_sync_pos;
wire vsync_line_tick = CLKEN && line_end;
wire vsync_match = (vsync_line_tick ? next_row : row) == compare_r7;
wire vsync_admit = vsync_match && !vsync_matched &&
                   (vsync_line_tick || (write_selected && selected == 5'd7));
// FR §19.7.2 p.219: the new frame's parity takes effect before R7=0.
// In either interlace mode the even field uses C0=R0/2.
wire vsync_mid_on_line = vsync_line_tick && interlace_mode[0] &&
                        !(frame_end ? next_frame_odd : frame_odd);
wire vsync_mid_tick = CLKEN && next_hcc == {1'b0, h_total[7:1]};
wire vsync_arm_mid = vsync_admit && vsync_mid_on_line && !vsync_mid_tick;
// MODEL LIMIT (B26): reserve the midpoint on natural row entry and
// cancel the pending event if R8 or R7 removes its match. Midpoint bus
// write ordering needs original-CPC probes. Live R7 retains §16.4.3.
wire vsync_mid_event = vsync_mid_pending && vsync_mid_tick && !vsync_line_tick &&
                       vsync_match && interlace_mode[0];
wire vsync_event = (vsync_admit && !vsync_arm_mid) || vsync_mid_event;
// FR §16.1 p.161: the fixed sixteen counts occur at C0=0,
// including after a midpoint onset and when the pin is hidden.
wire vsync_end = vsync_line_tick && vsc == 4'd15;
// FR §15.6 p.157: the natural row-entry compare sees the outgoing
// character. HSYNC starting at C0=0 can still blank DE on that line.
wire vsync_hidden = vsync_line_tick ? hsync_state :
                    CLKEN ? hsync_next || hsync_end : hsync_state || hsync_released;

assign SNAP_ADDR = selected;
assign SNAP_REGS = {cursor_addr_low, 2'd0, cursor_addr_high, start_addr[7:0],
                    2'd0, start_addr[13:8], 16'd0, 3'd0, max_raster, 6'd0, interlace_mode,
                    1'b0, v_sync_pos, 1'b0, v_displayed, 3'd0, v_adjust, 1'b0, v_total,
                    4'd0, h_sync_width, h_sync_pos, h_displayed, h_total};
assign SNAP_HCC = hcc;
assign SNAP_ROW = row;
assign SNAP_LINE = raster;
assign SNAP_C5 = adjustment; // FR §11.3.1 p.87: C5 independent of C9
assign SNAP_IN_ADJ = in_adjustment;
assign SNAP_HSC = hsc;
assign SNAP_HSYNC = hsync_state; // post-tick comparator, ahead of the pin
assign SNAP_VSYNC_R = VSYNC;
assign SNAP_VSW_ELAPSED = vsc;

// Type 2 only. FR §17.1 p.178, §17.4.3 pp.185–186: current, line and
// pending pointers can diverge. §16.4.3 p.171: VSYNC can count invisibly.
// §19.5.4 p.213, §§19.6.3–19.7.2 pp.217–219, §19.8.3 pp.227–228:
// the two parities and C9.IVM also run outside interlace.
assign SNAP_EXT = {33'd0, HSYNC, hsync_released, vertical_display, horizontal_display,
                   vsync_mid_pending, vsync_matched, vsync_counting,
                   opening_raster_match, at_line_opening, last_line_enabled,
                   previous_last_line, last_line, odd_origin_ivm, first_frame_line,
                   interlace_extra, next_frame_odd, frame_odd, ivm_raster,
                   next_line_addr, line_addr, video_addr};

// Foreign v3 has no pointer history, field parity or invisible events.
// Approximate an even field, normal display and the start-address row.
wire sna_raster_end = SNA_LINE == SNA_REGS[72 +: 5];
wire sna_origin = SNA_ROW == 0 && SNA_LINE == 0 && !SNA_ADJ;
// FR §12.4.1 pp.97–99: only an HSYNC already active at C0=0 blocks the
// last line. C3 reaches C0 exactly when the pulse began by then.
wire sna_opening_hs = SNA_HS && {4'd0, SNA_HSC} >= SNA_HCC;
wire sna_vde = !SNA_ADJ && SNA_ROW < SNA_REGS[48 +: 7];
wire [3:0] sna_ivm = SNA_LINE <= {1'b0, SNA_REGS[76:73]} ? SNA_LINE[3:0] :
                      SNA_LINE[3:0] - SNA_REGS[76:73] - 4'd1;
wire [62:0] derived = {SNA_HS, 1'b0, sna_vde, SNA_HCC < SNA_REGS[8 +: 8],
                       1'b0, SNA_ROW == SNA_REGS[56 +: 7], SNA_VS,
                       sna_raster_end, SNA_HCC == 0, !sna_origin && !sna_opening_hs, 1'b0,
                       !SNA_ADJ && !sna_opening_hs && sna_raster_end && SNA_ROW == SNA_REGS[32 +: 7],
                       1'b0, sna_origin, 1'b0, !sna_vde, 1'b0, sna_ivm,
                       sna_start_addr, sna_start_addr, sna_start_addr + {6'd0, SNA_HCC}};
wire [62:0] restore_state = SNA_EXT_VALID ? SNA_EXT[62:0] : derived;

assign MA = video_addr;
assign RA = ivm_mode ? {ivm_raster, frame_odd} : raster;
assign DE = horizontal_display && vertical_display;

always @(posedge CLOCK) begin
	if (!nRESET) begin
		hcc <= 0;
		row <= 0;
		raster <= 0;
		ivm_raster <= 0;
		frame_odd <= 0;
		next_frame_odd <= 0;
		adjustment <= 0;
		in_adjustment <= 0;
		interlace_extra <= 0;
		first_frame_line <= 0;
		odd_origin_ivm <= 0;
		line_addr <= 0;
		next_line_addr <= 0;
		video_addr <= 0;
		last_line <= 0;
		previous_last_line <= 0;
		last_line_enabled <= 0;
		at_line_opening <= 0;
		opening_raster_match <= 0;
		hsc <= 0;
		vsc <= 0;
		hsync_released <= 0;
		r2_jit_pending <= 0;
		r2_jit_count <= 0;
		hsync_state <= 0;
		VSYNC <= 0;
		vsync_counting <= 0;
		vsync_matched <= 0;
		vsync_mid_pending <= 0;
		horizontal_display <= 0;
		vertical_display <= 0;
	end else if (sna_seed) begin
		hcc <= SNA_HCC;
		row <= SNA_ROW;
		raster <= SNA_LINE;
		adjustment <= SNA_VTA;
		in_adjustment <= SNA_ADJ;
		hsc <= SNA_HSC;
		hsync_state <= SNA_HS;
		vsc <= SNA_VSW;
		VSYNC <= SNA_VS;
		{hsync_released, vertical_display, horizontal_display,
		 vsync_mid_pending, vsync_matched, vsync_counting,
		 opening_raster_match, at_line_opening, last_line_enabled,
		 previous_last_line, last_line, odd_origin_ivm, first_frame_line,
		 interlace_extra, next_frame_odd, frame_odd, ivm_raster,
		 next_line_addr, line_addr, video_addr} <= restore_state[61:0];
		// CLKEN cancels R2.JIT and M1 is not a data strobe.
		r2_jit_pending <= 0;
		r2_jit_count <= 0;
	end else begin
		if (vsync_line_tick) odd_origin_ivm <= 0;
		else if (enter_odd_origin_ivm) odd_origin_ivm <= 1;
		if (!vsync_match || vsync_admit) vsync_matched <= vsync_match;
		if (vsync_line_tick || vsync_mid_tick || !vsync_match || !interlace_mode[0])
			vsync_mid_pending <= vsync_arm_mid;
		if (vsync_event && (!vsync_counting || vsync_end)) begin
			vsync_counting <= 1;
			VSYNC <= !vsync_hidden;
			vsc <= 0;
		end else if (vsync_counting && vsync_line_tick) begin
			vsc <= vsc + 4'd1;
			if (vsync_end) begin
				vsync_counting <= 0;
				VSYNC <= 0;
			end
		end

		if (timing_write) begin
			// FR §12.4.1 p.97. During the first character,
			// a write uses the new R4 and the opening R9.
			if (at_line_opening) begin
				if (selected == 5'd4)
					last_line <= !hsync_state && !previous_last_line &&
					             row == compare_r4 && opening_raster_match;
			end else if (last_line_enabled && !previous_last_line &&
			             !hsync_state && last_line_match) begin
				last_line <= 1;
			end
		end

		if (CLKEN) r2_jit_pending <= 0;
		else if (r2_jit_write) begin
			r2_jit_pending <= 1;
			r2_jit_count <= 3'd6;
		end else if (r2_jit_pending) begin
			if (r2_jit_count == 0) begin
				hsync_state <= 1;
				r2_jit_pending <= 0;
			end else r2_jit_count <= r2_jit_count - 3'd1;
		end

		if (CLKEN) begin
			hcc <= next_hcc;
			at_line_opening <= line_end;
			video_addr <= line_end ? line_addr_on_wrap : next_video_addr;
			hsync_state <= hsync_next;
			// Clear C3 on the release edge too: an R2.JIT start inside the
			// release character counts R3 from zero (FR §14.7.1 pp.143–144).
			// hsync_end excludes the §15.3.1–2 p.150 rollover, which still counts.
			hsc <= hsync_state && !hsync_end ? hsc + 4'd1 : 4'd0;
			hsync_released <= hsync_end;
			if (hsync_end && !last_line_match) last_line_enabled <= 1;
			if (hsync_end) previous_last_line <= last_line_match;

			// FR §17.4.3 pp.185–186: R12/R13 enter the pending pointer
			// at R1 during the last line. Handle R1=0 on the line seam.
			if (display_end && !line_end) begin
				horizontal_display <= 0;
				if (frame_end)
					next_line_addr <= start_addr;
				else if (address_raster_end)
					next_line_addr <= next_video_addr;
			end
			if (line_end) begin
				interlace_extra <= add_interlace_line;
				first_frame_line <= frame_end;
				opening_raster_match <= next_raster == max_raster;
				row <= next_row;
				raster <= next_raster;
				ivm_raster <= next_ivm_raster;
				// FR §19.5.4 p.213: reaching R6 determines the next
				// frame's parity independently of the current R8 mode.
				if (frame_end) frame_odd <= next_frame_odd;
				if (!add_interlace_line && next_row == v_displayed &&
				    (frame_end || next_row != row))
					next_frame_odd <= frame_end ? !next_frame_odd : !frame_odd;
				horizontal_display <= h_displayed != 0 && !hsync_next;
				if (frame_end || next_row == v_displayed)
					vertical_display <= frame_end && v_displayed != 0;
				line_addr <= line_addr_on_wrap;
				// Ordinary R1=0 uses the incoming raster and VMA.
				// The terminal transfer above uses the outgoing last-line state.
				if (h_displayed == 0 && (frame_end || next_address_raster_end))
					next_line_addr <= line_addr_on_wrap;
				if (restart_origin || add_interlace_line) in_adjustment <= 0;
				else if (in_adjustment) adjustment <= next_adjustment;
				else if (last_line) begin
					in_adjustment <= 1;
					adjustment <= 0;
				end
				last_line <= next_row == compare_r4 && next_raster == max_raster &&
				             !(hsync_end ? last_line_match : previous_last_line) &&
				             !hsync_next;
				last_line_enabled <= (next_row != 0 || next_raster != 0) &&
				                     !hsync_next;
			end
		end
	end
end

// The HSYNC pin follows the character-edge state one master clock later,
// as rtl/CRTC.v does. FR ACCC v1.11 §9.3.1 p.52: an R3=2 HSYNC makes
// GA40010 take a mode change and emit a 1-2 Pixel-M2 C-HSYNC on CRTC2;
// §9.3.4.1 p.54 lands that change after display resumes on CRTC 0, 1 and 2.
// The decap-derived syncgen_sync advances its delay chain on the same CCLK
// edge, so a pin released on that edge cleared the chain before C-HSYNC
// and its mode strobe (crtc2-mode-split-test). Both edges move together,
// so widths and the R2.JIT gap are unchanged.
// MODEL LIMIT (B26): the release must stay high past the GA's CCLK sample.
// One 64 MHz clock is the minimum; the MC6845 output delay is unmeasured.
always @(posedge CLOCK)
	HSYNC <= nRESET && (sna_seed ? restore_state[62] : hsync_state);

endmodule
