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


module ga40010 (
	input  clk,
	input  cen_16,
	input fast, // CPU won't WAIT
`ifdef VERILATOR
	input  clk_16,
`endif
	input  RESET_N,
	input [15:14] A,
	input [7:0] D,
	input  MREQ_N,
	input  M1_N,
	input  RD_N,
	input  IORQ_N,
	input  HSYNC_I,
	input  VIDEO_HSYNC_I,
	input  HSYNC_RESTART_I,
	input  VSYNC_I,
	input  DISPEN,
	input  VIDEO_DISPEN,
	input  DISPEN_SAMPLE_NEXT,

	output CCLK,
	output CCLK_EN_P,
	output CCLK_EN_N,
	output reg PHI_N,
	output reg PHI_EN_N,
	output reg PHI_EN_P,

	output reg RAS_N,
	output CAS_N,
	output READY,
	output reg CASAD_N,
	output CPU_N,
	output MWE_N,
	output E244_N,
	output ROMEN_N,
	output RAMRD_N,
	output ROM,

	output [1:0] MODE,
	output HSYNC_O,
	output VSYNC_O,
	output SYNC_N,
	output reg INT_N,
	output VBLANK,

	output BLUE_OE_N,  // BLUE   50%
	output BLUE,       // BLUE  100%
	output GREEN_OE_N, // GREEN  50%
	output GREEN,      // GREN  100%
	output RED_OE_N,   // RED    50%
	output RED,        // RED   100%

	input        SNA_LOAD,
	input  [4:0] SNA_INKSEL,
	input [135:0] SNA_PALETTE,
	input  [7:0] SNA_CONFIG,
	// Restore contract (rtl/sna_apply.v): SNA_MAP applies the ROM
	// enables ahead of the restored opcode fetch. SNA_LOAD, on the saved
	// character edge, applies the registers above, restarts the video
	// pipeline and, with SNA_V3, seeds the sync/IRQ counters with their
	// post-edge values. Without SNA_V3 (v1/v2 images) the counters run on.
	input        SNA_MAP,
	input        SNA_V3,
	input        SNA_EXT_VALID,
	input [167:0] SNA_GA_EXT,
	input        SNA_HS,
	input        SNA_VS,
	input  [3:0] SNA_HSC,
	input  [1:0] SNA_VSDELAY,
	input  [5:0] SNA_INTCNT,
	input        SNA_INT_PENDING,
	output [167:0] SNAP_GA_EXT,

	output  [4:0] SNAP_INKSEL,
	output  [4:0] SNAP_BORDER,
	output [79:0] SNAP_INKR,
	output        SNAP_HROMEN,
	output        SNAP_LROMEN,
	output  [1:0] SNAP_MODE,
	output  [5:0] SNAP_INTCNT,
	output  [4:0] SNAP_HCNT
);

wire reset = ~RESET_N;

////// SEQUENCER ///////

// Start in phase with SDRAM. Machine reset must not restart the ring.
reg [7:0] S = 8'h00;
wire U204 = (reset & ~M1_N & ~IORQ_N & ~RD_N) | (S[6] & ~S[7]);

`ifdef VERILATOR
reg [7:0] S_a;

always @(posedge clk_16) begin
	S_a[0] <= ~S_a[7];
	S_a[1] <= S_a[0] | U204;
	S_a[2] <= S_a[1] | U204;
	S_a[3] <= S_a[2] | U204;
	S_a[4] <= S_a[3] | U204;
	S_a[5] <= S_a[4] | U204;
	S_a[6] <= S_a[5] | U204;
	S_a[7] <= S_a[6];
end
`endif

always @(posedge clk) begin
	if (cen_16) begin
		S[0] <= ~S[7];
		S[1] <= S[0] | U204;
		S[2] <= S[1] | U204;
		S[3] <= S[2] | U204;
		S[4] <= S[3] | U204;
		S[5] <= S[4] | U204;
		S[6] <= S[5] | U204;
		S[7] <= S[6];
	end
end

///// SEQUENCER DECODE /////

`ifdef VERILATOR
reg PHI_N_a, RAS_N_a, CASAD_N_a;

always @(posedge clk_16) begin
	PHI_N_a <= (S[1] ^ S[3]) | (S[5] ^ S[7]);
	RAS_N_a <= (S[6] | ~S[2]) & S[0];
	CASAD_N_a <= RAS_N_a;
end
`endif

always @(posedge clk) begin
	if (cen_16) begin
		PHI_N <= (S[1] ^ S[3]) | (S[5] ^ S[7]);
		RAS_N <= (S[6] | ~S[2]) & S[0];
		CASAD_N <= RAS_N;
	end
end

assign PHI_EN_N = cen_16 & (S == 8'hc0 || S == 8'h03 || S == 8'h3f || S == 8'hfc);
assign PHI_EN_P = cen_16 & (S == 8'h00 || S == 8'h0f || S == 8'hff || S == 8'hf0);

`ifdef VERILATOR
/* verilator lint_off UNOPTFLAT */
wire   READY_a = (~CASAD_N_a & READY_a) | (S[3] & ~S[6]);
/* verilator lint_on UNOPTFLAT */
`endif
rslatch ready_l(clk, S[3] & ~S[6], CASAD_N, READY);

assign CPU_N = ~(S[1] & ~S[7]);
assign CCLK = ~(S[2] | S[5]);
assign CCLK_EN_P = cen_16 & (S == 8'he0);
assign CCLK_EN_N = cen_16 & (S == 8'h03);
assign MWE_N = ~(RD_N & S[0] & S[5]);
assign E244_N = ~(~IORQ_N & S[2] & S[3]);

///// CAS GENERATION /////

`ifdef VERILATOR
wire CAS_N_a;
casgen casgen(.*, .CAS_N(CAS_N_a));
`endif
casgen_sync casgen_sync(.*);

///// SYNC AND IRQ GEN /////

wire sna_seed = SNA_LOAD & SNA_V3;

`ifdef VERILATOR
wire HSYNC_O_a, VSYNC_O_a, INT_N_a, HCNTLT28_a;
syncgen syncgen(.*, .VSYNC_O(VSYNC_O_a), .HSYNC_O(HSYNC_O_a), .INT_N(INT_N_a), .HCNTLT28(HCNTLT28_a));
`endif
wire HCNTLT28, mode_sync_en;
wire [47:0] SNA_SYNC_EXT = SNA_GA_EXT[47:0];
wire [47:0] SNAP_SYNC_EXT;
syncgen_sync syncgen_sync(.*);
assign VBLANK = HCNTLT28;

////// REGISTERS /////

reg  [4:0] inksel;
reg  [4:0] border;
reg  [4:0] inkr[16];
wire       irq_reset;
reg        hromen;
reg        lromen;
reg        mode1;
reg        mode0;

wire       reg_latch = (S[0] & S[7]) | (fast & ~E244_N);
wire       reg_sel   = reg_latch & ~IORQ_N & ~A[15] & A[14] & M1_N;
wire       ink_en    = reg_sel & ~D[7] & ~D[6];
wire       border_en = reg_sel & ~D[7] &  D[6] &  inksel[4];
wire       ctrl_en   = reg_sel &  D[7] & ~D[6];
wire       inkr_en   = reg_sel & ~D[7] &  D[6] & ~inksel[4];

assign     irq_reset = ctrl_en & D[4];

always @(posedge clk) begin
	if (SNA_LOAD) begin
		integer i;
		inksel <= SNA_INKSEL;
		for (i = 0; i < 16; i = i + 1) inkr[i] <= SNA_PALETTE[(i*8) +: 5];
		border <= SNA_PALETTE[128 +: 5];
		{hromen, lromen, mode1, mode0} <= SNA_CONFIG[3:0];
	end
	else if (SNA_MAP) {hromen, lromen} <= SNA_CONFIG[3:2];
	else begin
		if (ink_en) inksel <= D[4:0];
		if (reset) border <= 5'b10000; else if (border_en) border <= D[4:0];
		if (reset) {hromen, lromen, mode1, mode0} <= 0;
		else if (ctrl_en) {hromen, lromen, mode1, mode0} <= D[3:0];
		if (inkr_en) inkr[inksel[3:0]] <= D[4:0];
	end
end

assign MODE = {mode1, mode0};

assign SNAP_INKSEL = inksel;
assign SNAP_BORDER = border;
genvar gi;
generate
	for (gi = 0; gi < 16; gi = gi + 1) begin: gen_snap_inkr
		assign SNAP_INKR[gi*5 +: 5] = inkr[gi];
	end
endgenerate
assign SNAP_HROMEN = hromen;
assign SNAP_LROMEN = lromen;
assign SNAP_MODE = {mode1, mode0};

/////// ROM/RAM MAPPING /////////

wire rom = (~lromen & ~A[15] & ~A[14]) | (~hromen & A[15] & A[14]);
assign ROM = rom;
assign ROMEN_N = ~rom | MREQ_N | RD_N;
assign RAMRD_N =  rom | MREQ_N | RD_N;

////// VIDEO DATA BUFFER ///////

`ifdef VERILATOR
wire vidbuf_clk = S_a[3] | CAS_N_a;
reg DISPEN_BUF_a;
reg [7:0] VIDEO_BUF_a;
always @(posedge vidbuf_clk) begin
	DISPEN_BUF_a <= DISPEN;
	VIDEO_BUF_a <= D;
end
`endif

wire vidbuf_clk_en = cen_16 & (S == 8'he0 || S == 8'h03);
reg DISPEN_BUF;
reg DISPEN_SAMPLE_PENDING;
initial DISPEN_SAMPLE_PENDING = 1'b0;
reg [7:0] VIDEO_BUF;
// SNA does not serialize pending prefetches. A byte becomes eligible only
// after a real post-apply fetch; loading an old VIDEO_BUF cannot publish it.
reg VIDEO_BUF_VALID = 1'b0;
// Snapshot extension, GA owner (SNAP_GA_EXT): sync/IRQ state at 47:0
// (syncgen_sync), the video model at 112:48, the video buffer at 123:113;
// 167:124 zero. A foreign image restarts the video path empty in the
// restored mode: no pre-restore byte may escape.
wire [64:0] video_state, video_seed;
wire [64:0] video_derived = {video_state[64], 6'd0, 2'b11, 2'b00, 15'd0, 5'd0,
                             8'd0, 2'b00, 1'b0, {3{SNA_CONFIG[1:0]}}, 8'd0, 1'b0, 8'd0};
assign video_seed = SNA_EXT_VALID ? SNA_GA_EXT[112:48] : video_derived;
wire [10:0] vbuf_seed = SNA_EXT_VALID ? SNA_GA_EXT[123:113] : 11'd0;
always @(posedge clk) begin
	if (reset) VIDEO_BUF_VALID <= 1'b0;
	else if (SNA_LOAD) VIDEO_BUF_VALID <= vbuf_seed[10];
	else if (vidbuf_clk_en) VIDEO_BUF_VALID <= 1'b1;
end
always @(posedge clk) begin
	// The byte still arrives at S=e0/03. In the qualified Type 0
	// conflict, sample settled DE before the next serializer load.
	DISPEN_SAMPLE_PENDING <= SNA_LOAD ? vbuf_seed[9] :
	                         !reset && vidbuf_clk_en && DISPEN_SAMPLE_NEXT;
	if (SNA_LOAD) {DISPEN_BUF, VIDEO_BUF} <= vbuf_seed[8:0];
	else begin
		if (vidbuf_clk_en) begin
			// The advancing Type 0 R6 conflict owns both raw observations.
			// Otherwise sample the display tag paired with the accepted byte.
			DISPEN_BUF <= DISPEN_SAMPLE_NEXT ? DISPEN : VIDEO_DISPEN;
			VIDEO_BUF <= D;
		end
		if (DISPEN_SAMPLE_PENDING && !reset)
			DISPEN_BUF <= DISPEN;
	end
end
assign SNAP_GA_EXT = {44'd0, VIDEO_BUF_VALID, DISPEN_SAMPLE_PENDING, DISPEN_BUF,
                      VIDEO_BUF, video_state, SNAP_SYNC_EXT};

//////// VIDEO CONTROL ////////



video video_sync(
	.MODEL_RESET(reset), .PHASE_P(PHI_EN_P), .PHASE_N(PHI_EN_N),
	.SNA_SEED(SNA_LOAD), .SNA_STATE(video_seed), .SNAP_STATE(video_state),
	.clk(clk),
	.cen_16(cen_16),
	.S(S),
	.DISPEN_BUF(DISPEN_BUF),
	.PHI_N(PHI_N),
	.MODE({mode1, mode0}),
	.SHAPED_HSYNC(HSYNC_O),
	.MODE_SYNC_EN(mode_sync_en),
	.VIDEO(VIDEO_BUF), .VIDEO_VALID(VIDEO_BUF_VALID),
	.BORDER(border),
	.INKR(inkr),
	.FORCE_BLANK(HCNTLT28 | VIDEO_HSYNC_I),
	.BLUE_OE_N(BLUE_OE_N),
	.BLUE(BLUE),
	.GREEN_OE_N(GREEN_OE_N),
	.GREEN(GREEN),
	.RED_OE_N(RED_OE_N),
	.RED(RED)
);

endmodule
