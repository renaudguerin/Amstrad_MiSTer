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

// Implements progressive timing, IVM addressing, the interlace VSYNC midpoint
// and the interlace extra line. Cursor output is not implemented.
// MODEL LIMIT [C2-PIN-TIMING]: the timing of R0/R2/R3 writes and of VSYNC
// within one character is not measured on a CRTC 2.
module crtc_type2 (
	input            CLOCK,
	// Active-high pulses at character start and 44 master clocks later.
	input            CLKEN, nCLKEN,
	input            nRESET,
	input            ENABLE,
	// A CPU write whose strobe began before CLKEN and is held off ENABLE
	// until the clock after it (crtc_wr_deferred in Amstrad_motherboard.v).
	input            WRITE_HELD,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	// A v3 snapshot load replaces the character tick with its post-edge state
	// (see sna_apply.v).
	input            SNA_LOAD, SNA_V3,
	input      [4:0] SNA_ADDR,
	input    [143:0] SNA_REGS,
	input      [7:0] SNA_HCC,
	input      [6:0] SNA_ROW,
	input      [4:0] SNA_LINE, SNA_VTA,
	input      [3:0] SNA_HSC, SNA_VSW,
	input            SNA_VS, SNA_HS, SNA_ADJ,
	output     [4:0] SNAP_ADDR,
	output   [127:0] SNAP_REGS,
	output     [7:0] SNAP_HCC,
	output     [6:0] SNAP_ROW,
	output     [4:0] SNAP_LINE, SNAP_C5,
	output     [3:0] SNAP_HSC, SNAP_VSW_ELAPSED,
	output           SNAP_VSYNC_R, SNAP_HSYNC, SNAP_IN_ADJ,
	output     [7:0] DO,
	output reg       HSYNC,
	output reg       VSYNC,
	output           DE,
	output    [13:0] MA,
	output     [4:0] RA
);

// CPU index and data registers. The board holds this separate bank
// in reset while deselected. Clearing it even on soft reset is inherited.
// The MC6845 /RESET description says control registers retain their values,
// as the shared Type 0/1 bank does here.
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

// R14 and R15 are readable (ACCC §21.2.2 p.245). There is no status register
// driver (§21.3.2 p.247); FF is neutral on the wired-AND bus.
// MODEL LIMIT [C2-REGISTER-READ]: §28.1.9 p.293 omits R14/R15 from the
// readable registers. The readback follows an emulator.
wire read_data = ENABLE && !nCS && R_nW && RS;
assign DO = !read_data ? 8'hff :
            selected == 5'd14 ? {2'b00, cursor_addr_high} :
            selected == 5'd15 ? cursor_addr_low : 8'h00;

wire [13:0] sna_start_addr = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
wire sna_seed = SNA_LOAD && SNA_V3;
wire data_port_write = !nCS && !R_nW && RS;
wire write_selected = ENABLE && data_port_write;
// A strobe may span a character edge. WRITE_HELD feeds comparisons
// at that edge but does not consume the first enabled clock of R4/R9.
reg write_seen;
wire first_write = write_selected && !write_seen;
always @(posedge CLOCK)
	write_seen <= nRESET && !SNA_LOAD && write_selected;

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

// C0 steps at CLKEN. C4, C9, the IVM address raster and adjustment
// count C5 step at line end. R6 selects parity for the next frame.
reg [7:0] hcc;
reg [6:0] row;
reg [4:0] raster;
reg [3:0] ivm_raster;
reg frame_odd, next_frame_odd;
reg [4:0] adjustment;
reg in_adjustment;
reg interlace_extra, first_frame_line, odd_origin_ivm;
// Keep the current line start for repeats, VMA' for the next transfer
// at wrap and the running VMA for character fetches.
reg [13:0] line_addr, next_line_addr;
reg [13:0] video_addr;
// Last Line has separate opening and write comparisons (§12.4.1 pp.97–99).
reg last_line, previous_last_line, last_line_enabled;
reg at_line_opening, opening_raster_match;
// Count HS in characters and VS in lines, including a hidden pulse.
reg [3:0] hsc, vsc;
// Internal HS changes at CLKEN or on a delayed write match. A release
// still hides VS starts for the rest of that character.
reg hsync_state;
reg hsync_released;
// A row match can reserve a midpoint even before the VS count starts.
reg vsync_counting, vsync_matched;
reg vsync_mid_pending;
// Horizontal and vertical display gates reopen on line and frame entry.
reg horizontal_display, vertical_display;

wire line_end = hcc == h_total;
wire [7:0] next_hcc = line_end ? 8'd0 : hcc + 8'd1;
wire raster_end = raster == max_raster;
// C5 can wrap during adjustment when software moves R5 below C5+1 (ACCC
// §11.3.1 p.87). Zero is then an ordinary counter value.
wire [4:0] next_adjustment = adjustment + 5'd1;
wire ordinary_frame_end = in_adjustment ? next_adjustment == v_adjust :
                          last_line && v_adjust == 0;
// Entering IVM on the first line of an odd frame repeats the origin with the
// current parity and line address (ACCC §19.6.3 p.218).
// MODEL LIMIT [C2-ODD-ORIGIN-IVM]: the order when the write coincides with
// the C0 rollover, or when R6=0, is not measured.
wire r8_write = write_selected && selected == 5'd8;
wire ivm_at_boundary = r8_write ? (&DI[1:0]) : ivm_mode;
wire enter_odd_origin_ivm = first_frame_line && frame_odd &&
                            r8_write && !ivm_mode && ivm_at_boundary;
wire repeat_odd_origin = (odd_origin_ivm || enter_odd_origin_ivm) && ivm_at_boundary;
// The parity set at C4=R6 selects an extra line after R5 (ACCC §19.6.3
// pp.217-218). Clearing the interlace bit during that line returns to
// ordinary C4/C9 counting.
wire add_interlace_line = !repeat_odd_origin && !interlace_extra && ordinary_frame_end &&
                          interlace_mode[0] && next_frame_odd;
wire frame_end = !repeat_odd_origin && (interlace_extra ? interlace_mode[0] :
                 ordinary_frame_end && !add_interlace_line);
wire restart_origin = frame_end || repeat_odd_origin;
wire [6:0] next_row = restart_origin ? 7'd0 : row + {6'd0, raster_end};
wire [4:0] next_raster = restart_origin || raster_end ? 5'd0 : raster + 5'd1;
// C9.IVM runs in every R8 mode and resets at C9=R9/2 and at the row end (ACCC
// §19.8.3 pp.227-228). C4 still uses the ordinary comparison.
wire [3:0] ivm_limit = max_raster[4:1];
wire ivm_raster_reset = restart_origin || raster_end || raster == {1'b0, ivm_limit};
wire [3:0] next_ivm_raster = ivm_raster_reset ? 4'd0 : ivm_raster + 4'd1;
// The address transfer compares C9.IVM without parity. With even R9 the row
// ends before that counter reaches its limit on the second half.
wire address_raster_end = ivm_mode ? ivm_raster == ivm_limit : raster_end;
wire next_address_raster_end = ivm_mode ? next_ivm_raster == ivm_limit :
                              next_raster == max_raster;
// Moving R1 away on entry still captures VMA' (ACCC §17.4.3 p.186).
// MODEL LIMIT [C2-R1-LIVE]: moving it onto C0 after entry does not.
// Either comparison can end display (§17.3 p.181, §17.5.1 p.187).
wire r1_on_entry = next_hcc == h_displayed;
wire at_r1 = hcc == h_displayed;
// HARDWARE VERIFIED [C2-START-DEADLINE]: on the last line an R12 OUT
// at C0=R1 still replaces the start byte (ACCC §20.3.3 p.243).
// MODEL LIMIT [C2-START-DEADLINE]: use the same deadline for R13 and
// the first enabled character of a held write. A later R1 write
// cannot trigger another transfer here.
wire frame_reload_open = frame_end && at_r1 && hcc != 0;
// R1=0 compares before the last line is evaluated (ACCC §17.4.3 p.186). On
// entry to a frame, only the AND half of the pointer reload runs.
wire [13:0] line_addr_on_wrap =
	repeat_odd_origin ? line_addr :
	frame_end && h_displayed == 0 ? next_line_addr & start_addr :
	frame_end || address_raster_end ? next_line_addr : line_addr;
// VMA counts through every character, even if a late R0 write makes C0
// overflow without starting a new line (ACCC §17.1 p.178).
wire [13:0] next_video_addr = video_addr + 14'd1;

// OUTI presents data before the character edge (ACCC §4.4.4 p.31).
// Both HS comparisons see it there (§14.5.4.2 p.141, §14.7.1 p.143).
// MODEL LIMIT [CRTC-R2-HELD-WRITE]: moving R2 away cancels the start.
// MODEL LIMIT [C2-R3-JIT]: moving R3 away can likewise extend a pulse.
wire held_write = WRITE_HELD && data_port_write;
wire [7:0] r2_compare = held_write && selected == 5'd2 ? DI : h_sync_pos;
wire [3:0] r3_compare = held_write && selected == 5'd3 ? DI[3:0] : h_sync_width;
wire r2_match = next_hcc == r2_compare;
// C3 wraps to zero at 16. A simultaneous R2 match keeps HS active
// and counting (ACCC §14.6 p.143, §15.3.1–2 p.150).
wire r3_match = hsc + 4'd1 == r3_compare && !r2_match;

// A later OUT can start HS by moving R2 onto C0, or end it by
// lowering R3 onto the live count (§14.5.4 pp.140–141, §14.7.1
// pp.143–144). C3 continues from the original start even if R2 moves.
// HARDWARE VERIFIED [C2-R3-JIT]: SHAKER AY 00C8 shows a dark band
// about four characters wide. The photo cannot locate the pin edge.
// MODEL LIMIT [C2-R3-JIT]: R2 retains priority on a live shrink.
wire r2_jit = selected == 5'd2 && DI == hcc && hcc != h_sync_pos;
wire r3_jit = selected == 5'd3 && DI[3:0] == hsc && hsc != 0 &&
              (h_sync_width == 0 || hsc < h_sync_width) && hcc != h_sync_pos;

// MODEL LIMIT [C2-R2-JIT]: OUT samples at +9. Seven clocks later
// the internal transition gives a +17 pin edge, four Pixel-M2 late.
// The current HS level determines direction until the next character.
reg [2:0] jit_delay;
wire jit_due = jit_delay == 1;
wire hsync_end = hsync_state && (CLKEN ? r3_match : jit_due);
wire hsync_next = hsync_state ? !hsync_end : (CLKEN ? r2_match : jit_due);

// French ACCC §12.4.1 pp.97–99. Test C4=R4 and C9=R9 at line opening
// even on frame restart. last_line_enabled gates only later R4/R9 writes.
// It starts closed at C4=C9=0 or under HS. A mismatch at HS end
// within the line opens it and clears previous_last_line. A match
// blocks repeat detection until another HS ends unequal.
wire [6:0] compare_r4 = write_selected && selected == 5'd4 ? DI[6:0] : v_total;
wire [4:0] compare_r9 = write_selected && selected == 5'd9 ? DI[4:0] : max_raster;
wire last_line_match = row == compare_r4 && raster == compare_r9;
wire timing_write = first_write && (selected == 5'd4 || selected == 5'd9);

// A match during HSYNC uses up the same 16-line interval as a visible VSYNC
// (ACCC §16.4.3 p.171). Remember it until C4 leaves R7.
wire [6:0] compare_r7 = write_selected && selected == 5'd7 ? DI[6:0] : v_sync_pos;
wire vsync_line_tick = CLKEN && line_end;
wire vsync_match = (vsync_line_tick ? next_row : row) == compare_r7;
wire vsync_admit = vsync_match && !vsync_matched &&
                   (vsync_line_tick || (write_selected && selected == 5'd7));
// The new frame's parity takes effect before R7=0 is compared (ACCC §19.7.2
// p.219). In either interlace mode the even field uses C0=R0/2.
wire vsync_mid_on_line = vsync_line_tick && interlace_mode[0] &&
                        !(frame_end ? next_frame_odd : frame_odd);
wire vsync_mid_tick = CLKEN && next_hcc == {1'b0, h_total[7:1]};
wire vsync_arm_mid = vsync_admit && vsync_mid_on_line && !vsync_mid_tick;
// MODEL LIMIT [C2-VSYNC-MIDPOINT]: entering the matching row reserves the
// midpoint. An R8 or R7 write that removes the match cancels the pending
// VSYNC. The order of a bus write on the midpoint itself is not measured. An
// R7 write that creates a match still follows §16.4.3.
wire vsync_mid_event = vsync_mid_pending && vsync_mid_tick && !vsync_line_tick &&
                       vsync_match && interlace_mode[0];
wire vsync_event = (vsync_admit && !vsync_arm_mid) || vsync_mid_event;
// The sixteen lines are counted at C0=0, also after a midpoint onset and when
// the pin is hidden (ACCC §16.1 p.161).
wire vsync_end = vsync_line_tick && vsc == 4'd15;
// The comparison on row entry sees the outgoing character's HSYNC (ACCC §15.6
// p.157). HSYNC starting at C0=0 can still blank DE on that line.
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
assign SNAP_C5 = adjustment; // C5 is independent of C9 (ACCC §11.3.1 p.87)
assign SNAP_IN_ADJ = in_adjustment;
assign SNAP_HSC = hsc;
assign SNAP_HSYNC = hsync_state; // state after the character tick, one clock ahead of the pin
assign SNAP_VSYNC_R = VSYNC;
assign SNAP_VSW_ELAPSED = vsc;

// SNA v3 has no pointer history, field parity or hidden sync state (ACCC
// §17.1 p.178, §17.4.3 pp.185-186, §16.4.3 p.171, §19.5.4 p.213). Assume an
// even field, normal display and the start address for this row. The IVM
// raster restarts at zero, so RA is wrong for at most one row.
wire sna_raster_end = SNA_LINE == SNA_REGS[72 +: 5];
wire sna_origin = SNA_ROW == 0 && SNA_LINE == 0 && !SNA_ADJ;
// Only an HSYNC already active at C0=0 blocks the last line (ACCC §12.4.1
// pp.97-99). C3 has reached C0 exactly when the pulse began by then.
wire sna_opening_hs = SNA_HS && {4'd0, SNA_HSC} >= SNA_HCC;
wire sna_vde = !SNA_ADJ && SNA_ROW < SNA_REGS[48 +: 7];
assign MA = video_addr;
assign RA = ivm_mode ? {ivm_raster, frame_odd} : raster;

// HARDWARE VERIFIED [C2-R6-ZERO-BYTES]: at the origin R6=0 masks
// the first byte only (SHAKER AP 009C/D, ACCC §18.3.2 p.191).
// MODEL LIMIT [C2-R6-ZERO-BYTES]: follow the two CCLK edges. The
// enables are pulses, so retain the phase for the whole byte.
reg second_byte;
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD || CLKEN) second_byte <= 0;
	else if (nCLKEN) second_byte <= 1;
end
wire origin_conflict = first_frame_line && v_displayed == 0;
assign DE = horizontal_display && vertical_display && (!origin_conflict || second_byte);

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
		jit_delay <= 0;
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
		hsync_released <= 1'b0;
		// V3 has no R1 history. Assume no earlier match before R1.
		vertical_display <= sna_vde || (sna_origin && SNA_HCC < SNA_REGS[8 +: 8]);
		horizontal_display <= SNA_HCC < SNA_REGS[8 +: 8];
		vsync_mid_pending <= 1'b0;
		vsync_matched <= SNA_ROW == SNA_REGS[56 +: 7];
		vsync_counting <= SNA_VS;
		opening_raster_match <= sna_raster_end;
		at_line_opening <= SNA_HCC == 0;
		last_line_enabled <= !sna_origin && !sna_opening_hs;
		previous_last_line <= 1'b0;
		last_line <= !SNA_ADJ && !sna_opening_hs && sna_raster_end && SNA_ROW == SNA_REGS[32 +: 7];
		odd_origin_ivm <= 1'b0;
		first_frame_line <= sna_origin;
		interlace_extra <= 1'b0;
		next_frame_odd <= !sna_vde;
		frame_odd <= 1'b0;
		ivm_raster <= 4'd0;
		next_line_addr <= sna_start_addr;
		line_addr <= sna_start_addr;
		video_addr <= sna_start_addr + {6'd0, SNA_HCC};
		// A snapshot starts on a character edge with no delayed transition.
		jit_delay <= 0;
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
			// During the first character a write uses the new R4 and the R9
			// match from the start of the line (ACCC §12.4.1 p.97).
			if (at_line_opening) begin
				if (selected == 5'd4)
					last_line <= !hsync_state && !previous_last_line &&
					             row == compare_r4 && opening_raster_match;
			end else if (last_line_enabled && !previous_last_line &&
			             !hsync_state && last_line_match) begin
				last_line <= 1;
			end
		end

		if (CLKEN) jit_delay <= 0;
		else if (first_write && (hsync_state ? r3_jit : r2_jit))
			jit_delay <= 3'd7;
		else if (jit_delay != 0) jit_delay <= jit_delay - 3'd1;

		// Both releases clear C3 for a restart in the same character
		// and sample the vertical match (ACCC §12.4.1 pp.97–98).
		hsync_state <= hsync_next;
		if (hsync_end) begin
			hsc <= 0;
			hsync_released <= 1;
			previous_last_line <= last_line_match;
			if (!last_line_match) last_line_enabled <= 1;
		end else if (CLKEN) begin
			hsc <= hsync_state ? hsc + 4'd1 : 4'd0;
			hsync_released <= 0;
		end

		// HARDWARE VERIFIED [C2-R1-LIVE]: OUT R1,0 at C0=0 gives a
		// border line. MODEL LIMIT [C2-R1-LIVE]: compare stored R1
		// between entries, before the first GA byte sample.
		// HARDWARE VERIFIED [C2-TERMINAL-BYTE]: if R1 has not closed
		// display, the last byte at R0 is border (ACCC §17.6.2 p.188).
		// MODEL LIMIT [C2-TERMINAL-BYTE]: close on the opposite CCLK
		// edge. Line entry reopens display without an R1 transfer.
		if (CLKEN && line_end)
			horizontal_display <= h_displayed != 0 && !hsync_next;
		else if ((CLKEN ? r1_on_entry : at_r1) || (nCLKEN && line_end))
			horizontal_display <= 0;

		// HARDWARE VERIFIED [C2-R6-LIVE]: outside C4=C9=0 a matching
		// OUT closes display before either byte (ACCC §§18.1–2 p.189).
		// MODEL LIMIT [C2-R6-LIVE]: compare stored R6 on every clock,
		// even in border. Frame entry below reopens display.
		// On the first raster the match remains reversible until
		// C0=R1 (ACCC §18.3.2 p.191). Closing display survives a restore.
		if (row == v_displayed && (!first_frame_line || at_r1))
			vertical_display <= 0;

		if (!CLKEN && frame_reload_open && write_selected) begin
			case (selected)
				5'd12: next_line_addr[13:8] <= DI[5:0];
				5'd13: next_line_addr[7:0] <= DI;
				default: ;
			endcase
		end

		if (CLKEN) begin
			hcc <= next_hcc;
			at_line_opening <= line_end;
			video_addr <= line_end ? line_addr_on_wrap : next_video_addr;
			// R12/R13 enter the pending pointer at R1 during the last line
			// (ACCC §17.4.3 pp.185-186). R1=0 is handled at the line end.
			if (r1_on_entry && !line_end) begin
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
				// Reaching R6 sets the next frame's parity, whatever R8 holds
				// (ACCC §19.5.4 p.213).
				if (frame_end) frame_odd <= next_frame_odd;
				if (!add_interlace_line && next_row == v_displayed &&
				    (frame_end || next_row != row))
					next_frame_odd <= frame_end ? !next_frame_odd : !frame_odd;
				if (frame_end || next_row == v_displayed)
					vertical_display <= frame_end;
				line_addr <= line_addr_on_wrap;
				// Ordinary R1=0 uses the incoming raster and VMA. The
				// transfer at the frame end above uses the outgoing last-line
				// state.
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

// The HSYNC pin follows internal HS one master clock later, including
// live write matches. At R3=2 the Gate Array must emit a 1-2 Pixel-M2
// C-HSYNC (ACCC §9.3.1 p.52) and take a mode change after display
// resumes (§9.3.4.1 p.54). The sync generator advances
// its delay chain on the same CCLK edge, so a pin released on that edge would
// clear the chain before C-HSYNC and its mode strobe. Both edges move
// together, so widths are unchanged.
// MODEL LIMIT [C2-HSYNC-PIN]: the release must stay high past the Gate
// Array's CCLK sample. One 64 MHz clock is the minimum. The real MC6845
// output delay is not measured.
always @(posedge CLOCK)
	HSYNC <= nRESET && (sna_seed ? SNA_HS : hsync_state);

endmodule
