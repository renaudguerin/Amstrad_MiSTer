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
	// Both enables pulse high. CLKEN starts a 64-clock character.
	// nCLKEN marks the opposite CCLK edge at +44 on the discrete board.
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
	output           PROGRESSIVE, // Stored R8[1:0] is 0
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
// MODEL LIMIT [CRTC-CURSOR] Keep R10[6:5] for snapshot round trips.
// The CPC draws no hardware cursor (French §22 p.250). PlayCity sees
// the address and raster pulse, with blink and disable unmodelled.
reg [1:0] R10_cursor_mode;
reg [4:0] R10_cursor_start;
reg [4:0] R11_cursor_end;
reg [5:0] R12_start_addr_h;
reg [7:0] R13_start_addr_l;
reg [5:0] R14_cursor_h;
reg [7:0] R15_cursor_l;
reg [4:0] addr;

wire [7:0] e0_do, e1_do;
// HARDWARE VERIFIED [BOARD-CRTC-READ-BUS]: the chip leaves the bus alone while R/W
// selects a write, even when the CPU is reading.
assign DO = ENABLE && !nCS && R_nW ? (CRTC_TYPE ? e1_do : e0_do) : 8'hff;

// Wn means an enabled data write to Rn. Bn means the same write
// held off ENABLE. R16–31 decode to zero. The selected chip decides
// which registers store on CLOCK.
wire bus_write = !nCS && !R_nW;
wire [15:0] selected = bus_write && RS ? (16'b1 << addr) : 16'd0;
wire [15:0] enabled = ENABLE ? selected : 16'd0;
wire [15:0] held = WRITE_HELD ? selected : 16'd0;
wire [15:0] e0_store, e1_store;
wire [15:0] store = CRTC_TYPE ? e1_store : e0_store;

// A Type 0 R4 release can coincide with another store or an index write.
wire [6:0] e0_r4_data;
wire [6:0] r4_data = CRTC_TYPE ? DI[6:0] : e0_r4_data;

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
	else begin
		if (bus_write && ENABLE && !RS) addr <= DI[4:0];
		if (store[ 0]) R0_h_total       <= DI;
		if (store[ 1]) R1_h_displayed   <= DI;
		if (store[ 2]) R2_h_sync_pos    <= DI;
		if (store[ 3]) {R3_v_sync_width, R3_h_sync_width} <= DI;
		if (store[ 4]) R4_v_total       <= r4_data;
		if (store[ 5]) R5_v_total_adj   <= DI[4:0];
		if (store[ 6]) R6_v_displayed   <= DI[6:0];
		if (store[ 7]) R7_v_sync_pos    <= DI[6:0];
		if (store[ 8]) {R8_skew, R8_interlace} <= {DI[5:4], DI[1:0]};
		if (store[ 9]) R9_v_max_line    <= DI[4:0];
		if (store[10]) {R10_cursor_mode, R10_cursor_start} <= DI[6:0];
		if (store[11]) R11_cursor_end   <= DI[4:0];
		if (store[12]) R12_start_addr_h <= DI[5:0];
		if (store[13]) R13_start_addr_l <= DI;
		if (store[14]) R14_cursor_h     <= DI[5:0];
		if (store[15]) R15_cursor_l     <= DI;
	end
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
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nCLKEN(nCLKEN), .nRESET(nRESET),
	.addr(addr), .RS(RS), .DI(DI), .DO(e0_do),
	.regs(SNAP_REGS), .enabled(enabled), .held(held), .store(e0_store),
	.r4_data(e0_r4_data),
	.SNA_LOAD(SNA_LOAD), .SNA_V3(SNA_V3), .SNA_REGS(SNA_REGS[127:0]),
	.SNA_HCC(SNA_HCC), .SNA_ROW(SNA_ROW), .SNA_LINE(SNA_LINE),
	.SNA_ADJ(SNA_ADJ), .SNA_HSC(SNA_HSC), .SNA_HS(SNA_HS),
	.SNA_VS(SNA_VS), .SNA_VS_PIN(SNA_VS_PIN), .SNA_VSW(SNA_VSW),
	.hcc(e0_hcc), .row(e0_row), .line(e0_line), .in_adj(e0_in_adj),
	.VSYNC(e0_vsync), .vs_active(e0_vs_active), .vs_elapsed(e0_vs_elapsed),
	.FIELD(e0_field), .FRAME_FIELD(e0_frame_field),
	.DE(e0_de), .CURSOR(e0_cursor), .MA(e0_ma),
	.HSYNC(e0_hsync), .hsc(e0_hsc), .address_ra(e0_address_ra)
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
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET),
	.addr(addr), .RS(RS), .DI(DI), .DO(e1_do),
	.regs(SNAP_REGS), .enabled(enabled), .held(held), .store(e1_store),
	.SNA_LOAD(SNA_LOAD), .SNA_V3(SNA_V3), .SNA_REGS(SNA_REGS[127:0]),
	.SNA_HCC(SNA_HCC), .SNA_ROW(SNA_ROW), .SNA_LINE(SNA_LINE),
	.SNA_ADJ(SNA_ADJ), .SNA_VTA(SNA_VTA), .SNA_HSC(SNA_HSC), .SNA_HS(SNA_HS),
	.SNA_VS(SNA_VS), .SNA_VS_PIN(SNA_VS_PIN), .SNA_VSW(SNA_VSW),
	.hcc(e1_hcc), .row(e1_row), .line(e1_line), .in_adj(e1_in_adj),
	.VSYNC(e1_vsync), .vs_active(e1_vs_active), .vs_elapsed(e1_vs_elapsed),
	.FIELD(e1_field), .FRAME_FIELD(e1_frame_field),
	.DE(e1_de), .CURSOR(e1_cursor), .MA(e1_ma),
	.HSYNC(e1_hsync), .hsc(e1_hsc), .HSYNC_RESTART(e1_hsync_restart),
	.c5(e1_c5)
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
assign PROGRESSIVE = R8_interlace == 2'b00;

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
