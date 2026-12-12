// ====================================================================
//
//  Amstrad CPC Gate Array
//  Based on 40010-simplified_V03.pdf by Gerald
//
//  Copyright (C) 2020 Gyorgy Szombathelyi <gyurco@freemail.hu>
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
//
//============================================================================

module ga40010_test (
	input clk,
	input RESET_N,
	input SNA_LOAD,
	input [15:0] A,
	input [7:0] RAM_DIN,
	input [7:0] CPU_DIN,
	input MREQ_N,
	input M1_N,
	input RD_N,
	input WR_N,
	input IORQ_N,
	input CRTC_TYPE,

	output reg CEN_16,
	output PHI_N,
	output PHI_EN_P,
	output PHI_EN_N,
	output READY,
	output INT_N,
	output RAS_N,
	output CAS_N,
	output CPU_N,
	output [15:1] VRAM_ADDR,

	output HSYNC,
	output VSYNC,
	output CRTC_HSYNC_RAW,
	output CRTC_VSYNC_RAW, CRTC_VSYNC_LOGICAL, GA_VBLANK_RAW,
	output CRTC_DE_RAW,
	output [7:0] CRTC_C0,
	output [7:0] CRTC_R2, CRTC_R3,
	output [1:0] GA_MODE_REQUEST,
	output [6:0] CRTC_PHASE, CRTC_ROW,
	output [4:0] CRTC_RASTER,
	output [7:0] GA_SEQ,
	output [1:0] GA_VIDEO_MODE,
	output [5:0] GA_INTCNT,
	output [4:0] GA_HCNT,
	output CRTC_RESTART,
	output GA_MODE_SYNC,
	output GA_MODE_IS_0,
	output BLUE_OE_N,
	output BLUE,
	output GREEN_OE_N,
	output GREEN,
	output RED_OE_N,
	output RED
);


//// SIMULATION CLOCK GENERATOR
reg [1:0] div;
wire      clk_16 = div[1];

always @(posedge clk) begin
	div <= div + 1'd1;
	CEN_16 <= 0;
	if (div == 0) CEN_16 <= 1;
end

/// GA INSTANCE ////

wire CCLK_EN_P, CCLK_EN_N;
wire E244_N;
wire [7:0] D = E244_N ? RAM_DIN : CPU_DIN;

ga40010 ga40010 (
	.clk(clk),
	.cen_16(CEN_16),
	.clk_16(clk_16),
	.fast(0),
	.RESET_N(RESET_N),
	.A(A[15:14]),
	.D(D),
	.MREQ_N(MREQ_N),
	.M1_N(M1_N),
	.RD_N(RD_N),
	.IORQ_N(IORQ_N),
	.HSYNC_I(CRTC_HSYNC),
	.VIDEO_HSYNC_I(CRTC_HSYNC),
	.HSYNC_RESTART_I(crtc_hsync_restart),
	.VSYNC_I(CRTC_VSYNC),
	.DISPEN(CRTC_DE), .VIDEO_DISPEN(CRTC_DE), .DISPEN_SAMPLE_NEXT(de_sample_next),
	.CCLK(),
	.CCLK_EN_P(CCLK_EN_P),
	.CCLK_EN_N(CCLK_EN_N),
	.PHI_N(PHI_N),
	.PHI_EN_N(PHI_EN_N),
	.PHI_EN_P(PHI_EN_P),
	.RAS_N(RAS_N),
	.CAS_N(CAS_N),
	.READY(READY),
	.CASAD_N(),
	.CPU_N(CPU_N),
	.MWE_N(),
	.E244_N(E244_N),
	.ROM(), .MODE(),
	.SNAP_INKSEL(), .SNAP_BORDER(), .SNAP_INKR(),
	.SNAP_HROMEN(), .SNAP_LROMEN(), .SNAP_MODE(),
	.ROMEN_N(),
	.RAMRD_N(),
	.HSYNC_O(HSYNC),
	.VSYNC_O(VSYNC),
	.SYNC_N(),
	.INT_N(INT_N),
	.BLUE_OE_N(BLUE_OE_N),
	.BLUE(BLUE),
	.GREEN_OE_N(GREEN_OE_N),
	.GREEN(GREEN),
	.RED_OE_N(RED_OE_N),
	.RED(RED),
	.VBLANK(),

	.SNA_LOAD(1'b0),
	.SNA_MAP(1'b0), .SNA_V3(1'b0), .SNA_EXT_VALID(1'b0), .SNA_GA_EXT(168'd0), .SNA_HS(1'b0), .SNA_VS(1'b0), .SNA_HSC(4'd0), .SNA_VSDELAY(2'd0), .SNA_INTCNT(6'd0), .SNA_INT_PENDING(1'b0), .SNAP_GA_EXT(),
	.SNA_INKSEL(5'd0),
	.SNA_PALETTE(136'd0),
	.SNA_CONFIG(8'd0),
	.SNAP_INTCNT(GA_INTCNT), .SNAP_HCNT(GA_HCNT)
);

/// CRTC INSTANCE ///
wire io_rd = ~(RD_N | IORQ_N);
wire io_wr = ~(WR_N | IORQ_N);
wire [7:0] crtc_dout;
wire [13:0] MA;
wire [4:0] RA;
wire CRTC_HSYNC;
wire crtc_hsync_restart;
wire CRTC_VSYNC;
wire CRTC_DE, de_sample_next;

assign VRAM_ADDR = {MA[13:12], RA[2:0], MA[9:0]};
assign CRTC_HSYNC_RAW = CRTC_HSYNC;
assign CRTC_VSYNC_RAW = CRTC_VSYNC;
assign CRTC_VSYNC_LOGICAL = crtc.VSYNC_r;
assign GA_VBLANK_RAW = ga40010.HCNTLT28;
assign CRTC_DE_RAW = CRTC_DE;
// Test-only timing taps. Keeping these at the integration boundary lets the
// fixture schedule a real CPC OUT cycle and measure the GA-visible result
// without adding observability ports to production CRTC RTL.
assign CRTC_C0 = crtc.hcc;
assign CRTC_R2 = crtc.R2_h_sync_pos;
assign CRTC_R3 = {crtc.R3_v_sync_width,crtc.R3_h_sync_width};
assign GA_MODE_REQUEST = {ga40010.mode1,ga40010.mode0};
assign CRTC_PHASE = crtc.hsync_char_phase;
assign CRTC_ROW = crtc.row;
assign CRTC_RASTER = crtc.line;
assign GA_SEQ = ga40010.S;
assign GA_VIDEO_MODE = {ga40010.video_sync.mode_is_2,ga40010.video_sync.mode_is_1};
assign CRTC_RESTART = crtc_hsync_restart;
assign GA_MODE_SYNC = ga40010.mode_sync_en;
assign GA_MODE_IS_0 = ga40010.video_sync.mode_is_0;

CRTC crtc
(
    .HSYNC_WRAP_DISPLAY(),
	.CLOCK(clk),
	.CLKEN(CCLK_EN_N),
	.nCLKEN(CCLK_EN_P),
	.nRESET(RESET_N),
	.CRTC_TYPE(CRTC_TYPE),

	.ENABLE(io_rd | io_wr),
	.R4_PENDING(1'b0), .WRITE_HELD(1'b0),
	.nCS(A[14]),
	.R_nW(A[9]),
	.RS(A[8]),
	.DI(CPU_DIN),
	.DO(crtc_dout),

	.SNA_LOAD(SNA_LOAD),
	.SNA_HCC(8'd0), .SNA_ROW(7'd0), .SNA_LINE(5'd0), .SNA_VTA(5'd0), .SNA_HSC(4'd0), .SNA_VSW(4'd0), .SNA_VS(1'b0), .SNA_HS(1'b0), .SNA_ADJ(1'b0), .SNA_V3(1'b0), .SNA_EXT_VALID(1'b0), .SNA_EXT(96'd0), .SNAP_EXT(),
	.SNA_ADDR(5'd0),
	.SNA_REGS(144'd0),

	.VSYNC(CRTC_VSYNC),
	.HSYNC(CRTC_HSYNC),
	.HSYNC_RESTART(crtc_hsync_restart),
	.DE(CRTC_DE), .DE_SAMPLE_NEXT(de_sample_next),
	.SNAP_ADDR(), .SNAP_REGS(), .SNAP_HCC(), .SNAP_ROW(),
	.SNAP_LINE(), .SNAP_C5(), .SNAP_IN_ADJ(), .SNAP_HSC(),
	.SNAP_HSYNC(), .SNAP_VSYNC_R(), .SNAP_VSW_ELAPSED(),
	.FRAME_FIELD(),
	.FIELD(),
	.CURSOR(),

	.MA(MA),
	.RA(RA)
);

endmodule
