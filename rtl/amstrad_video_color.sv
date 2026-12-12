// Copyright (C) 2018-2019 Sorgelig
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Top-level CPC/Plus colour conversion and pixel-enable boundary.
// Extracted from Amstrad.sv; classic DAC conversion remains in color_mix.
module amstrad_video_color (
    input CLK_VIDEO, ce_16, hq2x, pixel_rate_select, plus_mode,
    // B6 raw vertical-blank tag, sampled by the motherboard on the native
    // dot enable beside the pixel it belongs to
    // (hardware observations).
    input pixel_vblank,
    input [1:0] mode,
    input [2:0] mix,
    input [3:0] r4, g4, b4,
    input hs, vs, hbl, vbl,
    output ce_pix,
    output [7:0] R_out, G_out, B_out,
    output HSync, VSync, HBlank, VBlank
);
reg ce_pix_fs;
always @(posedge CLK_VIDEO) begin
	reg [1:0] mode_fs;
	reg [1:0] mode_next;
	reg [1:0] cycle;
	reg       old_vsync;

	ce_pix_fs <= 0;

	if (ce_16) begin
		cycle <= cycle + 1'd1;

		case(mode_fs)
			2:   ce_pix_fs <= 1;
			1:   ce_pix_fs <= !cycle[0];
			0,3: ce_pix_fs <= !cycle[1:0];
		endcase

		old_vsync <= vs;
		if(~old_vsync & vs) begin
			mode_fs <= mode_next; //HQ2x friendly vmode
			mode_next <= 0;
			cycle <= 0;
		end

		// choose highest pixel rate during the whole active time
		if (~hbl && ~vbl && ~&mode && mode > mode_next) mode_next <= mode;
	end
end

assign ce_pix = (hq2x | pixel_rate_select) ? ce_pix_fs : ce_16;

// P2 RGB widening: the motherboard emits 4-bit channels. In classic mode
// the low two bits are the raw netlist {level, OE_N} pair, so color_mix
// keeps its exact GA-DAC behaviour bit-for-bit; in Plus mode the nibble is
// the native ASIC palette level and bypasses the GA table after expansion.

color_mix color_mix
(
	.clk_vid(CLK_VIDEO),
	.ce_pix(ce_pix),
	.mix(mix),

	.HSync_in(hs),
	.VSync_in(vs),
	.HBlank_in(hbl),
	.VBlank_in(vbl),
	.B_in(b4[1:0]),
	.G_in(g4[1:0]),
	.R_in(r4[1:0]),

	.HSync_out(HSync),
	.VSync_out(VSync),
	.HBlank_out(HBlank),
	.VBlank_out(VBlank),
	.B_out(B),
	.G_out(G),
	.R_out(R)
);

wire [7:0] B, G, R;

// Plus-native 4-bit expansion to the 8-bit video path (nibble * 17).
wire [7:0] R_plus_raw = {r4[3:0], r4[3:0]};
wire [7:0] G_plus_raw = {g4[3:0], g4[3:0]};
wire [7:0] B_plus_raw = {b4[3:0], b4[3:0]};

// Precompute the 16 contributions per channel to keep multipliers off the
// pixel path. Include nibble expansion and round down only after summing.
wire [15:0] luma_r [0:15], luma_g [0:15], luma_b [0:15];
genvar i;
generate
    for (i = 0; i < 16; i = i + 1) begin : plus_luma
        assign luma_r[i] = i * 17 * 59;
        assign luma_g[i] = i * 17 * 177;
        assign luma_b[i] = i * 17 * 20;
    end
endgenerate
wire [15:0] px_plus = luma_r[r4] + luma_g[g4] + luma_b[b4];
wire [7:0]  y_plus  = px_plus[15:8];

reg [7:0] R_plus, G_plus, B_plus;
always @(*) begin
	case (mix)
		3'd0, 3'd1: {R_plus, G_plus, B_plus} = {R_plus_raw, G_plus_raw, B_plus_raw}; // color
		3'd2:       {R_plus, G_plus, B_plus} = {8'd0, y_plus, 8'd0};                 // green
		3'd3:       {R_plus, G_plus, B_plus} = {y_plus, y_plus - px_plus[15:10], 8'd0}; // amber
		3'd4:       {R_plus, G_plus, B_plus} = {8'd0, y_plus, y_plus};               // cyan
		3'd5:       {R_plus, G_plus, B_plus} = {y_plus, y_plus, y_plus};             // gray
		default:    {R_plus, G_plus, B_plus} = {R_plus_raw, G_plus_raw, B_plus_raw};
	endcase
end

// Keep the converted Plus pixel with the sync/blanking tuple captured by
// color_mix on this same enable. gamma_corr consumes the previous tuple at
// the next pixel edge, so bypassing this register advances RGB by one pixel.
reg [23:0] plus_rgb;
always @(posedge CLK_VIDEO) begin
    if (ce_pix) plus_rgb <= {R_plus, G_plus, B_plus};
end

// B6 raw vertical-blank mask.  The tag gets the same ce_pix register as the
// converted colour beside it (color_mix for classic, plus_rgb for Plus), so
// a blank that changes inside the active area cannot black out the previous
// pixel.  Masking after conversion is what makes this exact zero: a classic
// force-blank DAC pair is a calibrated near-black entry, not 24-bit zero, and
// the horizontal force blank deliberately keeps that native rendering.
//
// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-08, Open-items Probe
// P1/6 (IMG_4435.HEIC under local/captures/plus-openitems-20261208-hardware/). A mid-frame Plus Full VBLANK
// leaves the first 8 two-dot pixels of a 24-pixel code visible on its first
// black line; the former live Gate Array bypass blanked one pixel (2 dots)
// earlier. Window-edge P2/4-P4/4 (2026-12-09, IMG_4442.heic-IMG_4444.heic
// under local/captures/plus-window-20261209-hardware/) put the first black dot
// on C0=62 dot 15: the Plus tag arrives here one dot ahead of its pixel
// (rtl/amstrad_video_presentation.v), and this register masks on it.
// Regressions: sim/plus plus-window-probe (P2-P4), plus-openitems-hardware
// (P1), run/plus_vblank_release_tests.
reg vbl_mask;
always @(posedge CLK_VIDEO) begin
    if (ce_pix) vbl_mask <= pixel_vblank;
end
wire vertical_pixel_blank = vbl_mask;
assign R_out = vertical_pixel_blank ? 8'd0 : (plus_mode ? plus_rgb[23:16] : R);
assign G_out = vertical_pixel_blank ? 8'd0 : (plus_mode ? plus_rgb[15:8] : G);
assign B_out = vertical_pixel_blank ? 8'd0 : (plus_mode ? plus_rgb[7:0] : B);
endmodule
