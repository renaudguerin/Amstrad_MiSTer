//============================================================================
//  Classic Amstrad CPC CRTC (HD6845S / UM6845R, selected by CRTC_TYPE)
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
//  Amstrad CPC CRTC Compendium v1.11, Serge Querne (Longshot / Logon System),
//  https://shaker.logonsystem.eu -- licensed CC BY-NC-ND 4.0. Its attribution
//  directive requires this notice in the source of CRTC emulation modules and
//  in the credits of any distributed product built from them. Individual rules
//  cite their ACCC section at the point of implementation.
//============================================================================
//
//  The board selects a chip under reset and holds that selection across
//  snapshot restore. The shared bank keeps its contents on soft reset.
//  Each chip owns its timing, address generation and read responses.
//  HSYNC_RESTART carries a Type 1 restart to the Gate Array even when the
//  HSYNC pin stays asserted.

module CRTC
(
	input            CLOCK,
	input            CLKEN,
	input            nCLKEN,
	input            nRESET,
	input            CRTC_TYPE,

	input            ENABLE,
	// A CPU write whose strobe began before CLKEN. The board holds it off
	// ENABLE until the clock after CLKEN (Amstrad_motherboard.v
	// crtc_wr_deferred).
	input            WRITE_HELD,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	output     [7:0] DO,

	// Restore contract (rtl/sna_apply.v): SNA_LOAD applies the register file.
	// With SNA_V3 it falls on the saved character edge (CLKEN). The counters
	// and every other timing flop take their post-edge values, which replace
	// that edge's tick. Hidden state is derived from the v3 fields. Without
	// SNA_V3 (v1/v2 images) the counters run on.
	input            SNA_LOAD,
	input      [4:0] SNA_ADDR,
	input    [143:0] SNA_REGS,
	input      [7:0] SNA_HCC,      // header A9
	input      [6:0] SNA_ROW,      // header AB
	input      [4:0] SNA_LINE,     // header AC
	input      [4:0] SNA_VTA,      // header AD
	input      [3:0] SNA_HSC,      // header AE
	input      [3:0] SNA_VSW,      // header AF
	input            SNA_VS,       // header B0 bit 0, the logical pulse
	input            SNA_VS_PIN,   // the VSYNC pin at the save
	input            SNA_HS,       // header B0 bit 1
	input            SNA_ADJ,      // header B0 bit 7
	input            SNA_V3,
	
	output           VSYNC,
	output           HSYNC,
	output           HSYNC_RESTART,
	output           DE,
	output           FIELD,
	output           FRAME_FIELD,
	output           CURSOR,

	output    [13:0] MA,
	output     [4:0] RA,

	output     [4:0] SNAP_ADDR,
	output   [127:0] SNAP_REGS,
	output     [7:0] SNAP_HCC,
	output     [6:0] SNAP_ROW,
	output     [4:0] SNAP_LINE,
	output     [4:0] SNAP_C5,
	output           SNAP_IN_ADJ,
	output     [3:0] SNAP_HSC,
	output           SNAP_HSYNC,
	output           SNAP_VSYNC_R,
	output     [3:0] SNAP_VSW_ELAPSED
);

reg [7:0] R0_h_total;
reg [7:0] R1_h_displayed;
reg [7:0] R2_h_sync_pos;
reg [3:0] R3_v_sync_width;
reg [3:0] R3_h_sync_width;
reg [6:0] R4_v_total;
reg [4:0] R5_v_total_adj;
reg [6:0] R6_v_displayed;
reg [6:0] R7_v_sync_pos;
reg [1:0] R8_skew;
reg [1:0] R8_interlace;
reg [4:0] R9_v_max_line;
reg [1:0] R10_cursor_mode;
reg [4:0] R10_cursor_start;
reg [4:0] R11_cursor_end;
reg [5:0] R12_start_addr_h;
reg [7:0] R13_start_addr_l;
reg [5:0] R14_cursor_h;
reg [7:0] R15_cursor_l;
reg [4:0] addr;

// SNA v3 has no address history. Restart both pointers at R12/R13.
// MODEL LIMIT [CRTC-SNA-LATCHES]: the type 0 line-end comparisons are made again
// on the restored line. Other engine-private latches and pending register writes
// restart idle.
wire [13:0] sna_r12r13 = {SNA_REGS[96 +: 6], SNA_REGS[104 +: 8]};
wire        sna_hde    = SNA_HCC < SNA_REGS[8 +: 8];
wire        sna_vde    = !SNA_ADJ && (SNA_ROW < SNA_REGS[48 +: 7]);
wire        sna_ivm    = (SNA_REGS[64 +: 2] == 2'b11);

wire [7:0] e0_do, e1_do;
assign DO = ENABLE && !nCS ? (CRTC_TYPE ? e1_do : e0_do) : 8'hff;

// Decode CPU writes once for both types. Each engine decides when a write
// affects its counters and comparators.
wire       write_selected = ~nCS & ~R_nW;

wire       r4_access = write_selected && RS && addr == 5'd4;
wire       e0_r4_store;
wire [6:0] e0_r4_data;

wire       bus_write = ENABLE & write_selected;
// Held R0/R5 feed separate Type 1 comparisons at CLKEN. The bank
// waits for ENABLE so neither write changes the outgoing vertical step.
wire       reg_data_write = !SNA_LOAD && bus_write && RS;
wire       r0_write = reg_data_write && (addr == 5'd0);
wire       r1_write = reg_data_write && (addr == 5'd1);
wire       r4_write = reg_data_write && (addr == 5'd4);
wire       r5_write = reg_data_write && (addr == 5'd5);
wire       r6_write = reg_data_write && (addr == 5'd6);
wire       r7_write = reg_data_write && (addr == 5'd7);
wire       r8_write = reg_data_write && (addr == 5'd8);
wire       r9_write = reg_data_write && (addr == 5'd9);
wire       r12_write = reg_data_write && (addr == 5'd12);
wire       r13_write = reg_data_write && (addr == 5'd13);

wire       held_data = CLKEN && WRITE_HELD && write_selected && RS;

// Store enabled writes on CLOCK so sub-character changes reach the pins.
// Type 0 R4 waits for release. Held Type 1 R0 and R5 feed their own
// comparisons at CLKEN without advancing the bank write.
always @(posedge CLOCK) begin
	if (SNA_LOAD) begin
		addr <= SNA_ADDR;
		R0_h_total       <= SNA_REGS[  0 +: 8];
		R1_h_displayed   <= SNA_REGS[  8 +: 8];
		R2_h_sync_pos    <= SNA_REGS[ 16 +: 8];
		{R3_v_sync_width,R3_h_sync_width} <= SNA_REGS[24 +: 8];
		R4_v_total       <= SNA_REGS[ 32 +: 7];
		R5_v_total_adj   <= SNA_REGS[ 40 +: 5];
		R6_v_displayed   <= SNA_REGS[ 48 +: 7];
		R7_v_sync_pos    <= SNA_REGS[ 56 +: 7];
		{R8_skew, R8_interlace} <= {SNA_REGS[69:68], SNA_REGS[65:64]};
		R9_v_max_line    <= SNA_REGS[ 72 +: 5];
		{R10_cursor_mode,R10_cursor_start} <= SNA_REGS[86:80] & 7'h7f;
		R11_cursor_end   <= SNA_REGS[ 88 +: 5];
		R12_start_addr_h <= SNA_REGS[ 96 +: 6];
		R13_start_addr_l <= SNA_REGS[104 +: 8];
		R14_cursor_h     <= SNA_REGS[112 +: 6];
		R15_cursor_l     <= SNA_REGS[120 +: 8];
	end
	else if (bus_write) begin
		if (~RS) addr <= DI[4:0];
		else begin
			case (addr)
				00: R0_h_total <= DI;
				01: R1_h_displayed <= DI;
				02: R2_h_sync_pos <= DI;
				03: {R3_v_sync_width,R3_h_sync_width} <= DI;
				04: if (CRTC_TYPE) R4_v_total <= DI[6:0];
				05: R5_v_total_adj <= DI[4:0];
				06: R6_v_displayed <= DI[6:0];
				07: R7_v_sync_pos <= DI[6:0];
				08: {R8_skew, R8_interlace} <= {DI[5:4],DI[1:0]};
				09: R9_v_max_line <= DI[4:0];
				10: {R10_cursor_mode,R10_cursor_start} <= DI[6:0];
				11: R11_cursor_end <= DI[4:0];
				12: R12_start_addr_h <= DI[5:0];
				13: R13_start_addr_l <= DI[7:0];
				14: R14_cursor_h <= DI[5:0];
				15: R15_cursor_l <= DI[7:0];
			endcase
		end
	end
	// French ACCC §§14.5.4,14.7.1 pp.140–143. The incoming character
	// sees both horizontal comparisons before the repeated ENABLE store.
	// HARDWARE VERIFIED [CRTC-R2-HELD-WRITE]: moving R2 away can cancel the pulse.
	// HARDWARE VERIFIED [C1-R3-ZERO]: Type 1 OUTI zero leaves paper continuous.
	// MODEL LIMIT [CRTC-HS-WINDOW]: held R3l also changes an old terminal.
	// Store R3 atomically. The vertical counter still uses the old byte on this edge.
	else if (held_data) begin
		if (addr == 5'd2) R2_h_sync_pos <= DI;
		if (addr == 5'd3) {R3_v_sync_width,R3_h_sync_width} <= DI;
	end
	if (!CRTC_TYPE && e0_r4_store && !SNA_LOAD) R4_v_total <= e0_r4_data;
end

wire [7:0] e0_hcc;
wire [4:0] e0_line;
wire [6:0] e0_row;
wire e0_in_adj;
wire [13:0] e0_ma;
wire e0_cursor;
wire e0_vsync, e0_vs_active, e0_field, e0_frame_field;
wire [3:0] e0_vs_elapsed;
wire e0_de;
wire [4:0] e0_address_ra;
wire [3:0] e0_hsc, e1_hsc;
wire e0_hsync, e1_hsync, e1_hsync_restart;

crtc_type0_engine crtc_type0_engine
(
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET), .nCLKEN(nCLKEN),
	.sna_hde(sna_hde), .sna_vde(sna_vde), .r1_write(r1_write), .r6_write(r6_write),
	.SNA_LOAD(SNA_LOAD),
	.sna_ivm(sna_ivm), .SNA_R9(SNA_REGS[72 +: 5]),
	.SNA_HCC(SNA_HCC), .SNA_LINE(SNA_LINE), .SNA_ADJ(SNA_ADJ),
	.DI(DI), .r0_write(r0_write), .r5_write(r5_write),
	.r7_write(r7_write), .r8_write(r8_write), .r9_write(r9_write),
	.r4_strobe(r4_access && (ENABLE || WRITE_HELD)), .r4_enabled(r4_write),
	.r4_data(e0_r4_data), .r4_store(e0_r4_store),
	.R0_h_total(R0_h_total), .R1_h_displayed(R1_h_displayed),
	.SNA_V3(SNA_V3), .SNA_HSC(SNA_HSC), .SNA_HS(SNA_HS),
	.R2_h_sync_pos(R2_h_sync_pos), .R3_h_sync_width(R3_h_sync_width),
	.R4_v_total(R4_v_total), .R5_v_total_adj(R5_v_total_adj),
	.R6_v_displayed(R6_v_displayed), .R7_v_sync_pos(R7_v_sync_pos),
	.R8_skew(R8_skew), .R8_interlace(R8_interlace), .R9_v_max_line(R9_v_max_line),
	.hcc(e0_hcc), .line(e0_line), .row(e0_row),
	.in_adj(e0_in_adj),
	.SNA_VS(SNA_VS), .SNA_VS_PIN(SNA_VS_PIN), .SNA_VSW(SNA_VSW),
	.VSYNC(e0_vsync), .vs_active(e0_vs_active), .vs_elapsed(e0_vs_elapsed),
	.FIELD(e0_field), .FRAME_FIELD(e0_frame_field),
	.SNA_ROW(SNA_ROW), .SNA_R7(SNA_REGS[56 +: 7]),
	.R3_v_sync_width(R3_v_sync_width),
	.start_addr({R12_start_addr_h, R13_start_addr_l}), .sna_start(sna_r12r13),
	.cursor_start(R10_cursor_start), .cursor_end(R11_cursor_end),
	.cursor_addr({R14_cursor_h, R15_cursor_l}),
	.DE(e0_de), .CURSOR(e0_cursor), .MA(e0_ma),
	.HSYNC(e0_hsync), .hsc(e0_hsc),
	.addr(addr), .RS(RS), .DO(e0_do), .address_ra(e0_address_ra)
);

wire [7:0] e1_hcc;
wire [4:0] e1_line, e1_c5;
wire [6:0] e1_row;
wire e1_in_adj;
wire [13:0] e1_ma;
wire e1_cursor;
wire e1_vsync, e1_vs_active, e1_field, e1_frame_field;
wire [3:0] e1_vs_elapsed;
wire e1_de;

crtc_type1_engine crtc_type1_engine
(
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET), .SNA_LOAD(SNA_LOAD),
	.DI(DI), .r0_write(r0_write), .r4_write(r4_write), .r5_write(r5_write),
	.r7_write(r7_write), .r8_write(r8_write), .r9_write(r9_write),
	.nCLKEN(nCLKEN), .r1_write(r1_write), .r6_write(r6_write),
	.R0_h_total(R0_h_total), .R1_h_displayed(R1_h_displayed),
	.SNA_V3(SNA_V3), .SNA_HSC(SNA_HSC), .SNA_HS(SNA_HS),
	.R2_h_sync_pos(R2_h_sync_pos), .R3_h_sync_width(R3_h_sync_width), .R4_v_total(R4_v_total),
	.R5_v_total_adj(R5_v_total_adj), .R6_v_displayed(R6_v_displayed),
	.R7_v_sync_pos(R7_v_sync_pos), .R8_interlace(R8_interlace),
	.R9_v_max_line(R9_v_max_line),
	.b0(held_data && addr == 0), .b1(held_data && addr == 1),
	.b5(held_data && addr == 5), .b6(held_data && addr == 6),
	.sna_ivm(sna_ivm), .sna_r9_odd(SNA_REGS[72]), .SNA_ROW(SNA_ROW),
	.SNA_LINE(SNA_LINE), .SNA_ADJ(SNA_ADJ), .SNA_VTA(SNA_VTA),
	.hcc(e1_hcc), .line(e1_line),
	.row(e1_row), .c5(e1_c5), .in_adj(e1_in_adj),
	.SNA_VS(SNA_VS), .SNA_VS_PIN(SNA_VS_PIN), .SNA_VSW(SNA_VSW),
	.VSYNC(e1_vsync), .vs_active(e1_vs_active), .vs_elapsed(e1_vs_elapsed),
	.FIELD(e1_field), .FRAME_FIELD(e1_frame_field),
	.SNA_R0(SNA_REGS[7:0]), .SNA_HCC(SNA_HCC),
	.sna_hde(sna_hde), .sna_vde(sna_vde), .SNA_R6(SNA_REGS[48 +: 7]),
	.start_addr({R12_start_addr_h, R13_start_addr_l}), .sna_start(sna_r12r13),
	.r12_write(r12_write), .r13_write(r13_write),
	.cursor_start(R10_cursor_start), .cursor_end(R11_cursor_end),
	.cursor_addr({R14_cursor_h, R15_cursor_l}),
	.CURSOR(e1_cursor), .MA(e1_ma),
	.DE(e1_de),
	.HSYNC(e1_hsync), .hsc(e1_hsc), .HSYNC_RESTART(e1_hsync_restart),
	.addr(addr), .RS(RS), .DO(e1_do)
);

assign MA = CRTC_TYPE ? e1_ma : e0_ma;
assign RA = CRTC_TYPE ? e1_line : e0_address_ra;
assign CURSOR = CRTC_TYPE ? e1_cursor : e0_cursor;

// Each chip owns its pin, width counter and Gate Array restart rule.
assign HSYNC = CRTC_TYPE ? e1_hsync : e0_hsync;
assign HSYNC_RESTART = CRTC_TYPE && e1_hsync_restart;
assign SNAP_HSC = CRTC_TYPE ? e1_hsc : e0_hsc;

assign VSYNC = CRTC_TYPE ? e1_vsync : e0_vsync;
assign FIELD = CRTC_TYPE ? e1_field : e0_field;
assign FRAME_FIELD = CRTC_TYPE ? e1_frame_field : e0_frame_field;

assign DE = CRTC_TYPE ? e1_de : e0_de;

assign SNAP_ADDR = addr;
assign SNAP_REGS = {
	R15_cursor_l,
	2'b00, R14_cursor_h,
	R13_start_addr_l,
	2'b00, R12_start_addr_h,
	3'b000, R11_cursor_end,
	1'b0, R10_cursor_mode, R10_cursor_start,
	3'b000, R9_v_max_line,
	2'b00, R8_skew, 2'b00, R8_interlace,
	1'b0, R7_v_sync_pos,
	1'b0, R6_v_displayed,
	3'b000, R5_v_total_adj,
	1'b0, R4_v_total,
	R3_v_sync_width, R3_h_sync_width,
	R2_h_sync_pos,
	R1_h_displayed,
	R0_h_total
};
assign SNAP_HCC = CRTC_TYPE ? e1_hcc : e0_hcc;
assign SNAP_ROW = CRTC_TYPE ? e1_row : e0_row;
assign SNAP_LINE = CRTC_TYPE ? e1_line : e0_line;
assign SNAP_C5 = CRTC_TYPE ? e1_c5 : 5'd0;
assign SNAP_IN_ADJ = CRTC_TYPE ? e1_in_adj : e0_in_adj;
assign SNAP_HSYNC = HSYNC;
assign SNAP_VSYNC_R = CRTC_TYPE ? e1_vs_active : e0_vs_active;
assign SNAP_VSW_ELAPSED = CRTC_TYPE ? e1_vs_elapsed : e0_vs_elapsed;

endmodule
