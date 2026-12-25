// Test fixture wrapping rtl/crt_filter.v for live blanking seam verification.
// Exposes raw sync inputs and regenerated/live sync and blanking outputs.

module crt_filter_blank_test_top (
	input  CLK,
	input  CE_4,
	input  HSYNC_I,
	input  VSYNC_I,
	input  BYTE_OWNER,
	input  H_CONTEXT_CLEAR,
	input  WRAPPED_HSYNC_REARM,
	input  [1:0] SYNC_FILTER,
	input  HSYNC_RAW,
	input  VSYNC_RAW,
	input  APPLY_PROFILE,
	input  VBLANK_RAW,
	output HSYNC_O,
	output VSYNC_O,
	output HBLANK,
	output HBLANK_LIVE,
	output VBLANK,
	output SHIFT,
	output START_GEN, END_GEN,
	output [15:0] SYNC_OBSERVATION,
	output HSYNC_SELECTED,
	output VSYNC_SELECTED,
	output HBLANK_SELECTED,
	output VBLANK_SELECTED,
	output NO_HSYNC_DEBUG
);

    // Run the production selector and the filter together. A reset edge
    // with CE_4 low applies a request without advancing acquisition.
    wire [20:0] observation;
    amstrad_display dut (
        .clk(CLK), .ce_16(1'b0), .ce_4(CE_4), .reset(APPLY_PROFILE),
        .sna_load(H_CONTEXT_CLEAR), .cpu_grant(1'b0), .sync_filter(SYNC_FILTER),
        .plus_mode(1'b0), .crtc_type(2'd0),
        .classic_byte_owner(BYTE_OWNER), .wrapped_hsync_rearm(WRAPPED_HSYNC_REARM),
        .classic_progressive(1'b0), .plus_progressive(1'b0),
        .hs_sel(HSYNC_I), .vs_sel(VSYNC_I),
        .source_field(1'b0), .source_frame_field(1'b0),
        .hsync_ga(HSYNC_RAW), .vsync_ga(VSYNC_RAW), .vblank_ga(VBLANK_RAW),
        .selected_source_rgb(12'd0),
        .hsync(HSYNC_SELECTED), .vsync(VSYNC_SELECTED),
        .hblank(HBLANK_SELECTED), .vblank(VBLANK_SELECTED),
        .ssm_sync_observation(observation),
        .field(), .frame_field(), .raw_crt(), .native_cadence(),
        .pixel_vblank(), .rgb(), .full_phase_valid(), .full_phase_rgb(), .full_phase_vblank()
    );

    assign SYNC_OBSERVATION = observation[19:4];
    assign SHIFT = SYNC_OBSERVATION[10];
    assign NO_HSYNC_DEBUG = SYNC_OBSERVATION[11];
    assign {HSYNC_O, VSYNC_O, HBLANK, VBLANK} = dut.filtered_tuple;
    assign START_GEN = dut.crtc_start_gen;
    assign END_GEN = dut.crtc_end_gen;

// Diagnostic only. No production profile consumes this extension.
// Live horizontal blank, driven directly by the selected raw CRTC HSYNC. The
// pulse alone is shorter than the acquisition blank, so it is extended to
// 1024 master clocks (64 CE_4 ticks). Counting master clocks keeps a
// three-Pixel-M2 (12-clock) R2.JIT displacement, which CE_4 would round away.
// HSYNC changes after a CLK edge, so the remainder starts one clock later and
// ends exactly 1024 clocks after the pin transition. Further edges inside the
// window do not restart it. A longer pulse still wins, and the ordinary Full
// blank takes over when horizontal sync is absent.
localparam [9:0] LIVE_HBLANK_REMAINDER = 10'd1022;
reg live_hblank_ext;
reg old_live_hsync;
reg [9:0] live_hblank_count;

initial begin
	live_hblank_ext = 0;
	old_live_hsync = 0;
	live_hblank_count = 0;
end

assign HBLANK_LIVE = NO_HSYNC_DEBUG ? HBLANK : (HSYNC_I | live_hblank_ext);

always @(posedge CLK) begin : liveblankgen
	old_live_hsync <= HSYNC_I;
	// A transition on the expiry edge belongs to the next window. Earlier
	// ones are ignored, so a malformed short cadence cannot extend the blank
	// indefinitely.
	if (~old_live_hsync & HSYNC_I &
			(~live_hblank_ext || live_hblank_count == 0)) begin
		live_hblank_ext <= 1;
		live_hblank_count <= LIVE_HBLANK_REMAINDER;
	end
	else if (live_hblank_ext) begin
		if (live_hblank_count == 0)
			live_hblank_ext <= 0;
		else
			live_hblank_count <= live_hblank_count - 1'd1;
	end
end

endmodule
