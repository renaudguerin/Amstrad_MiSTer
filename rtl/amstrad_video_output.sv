// Copyright (C) 2018-2019 Sorgelig
// SPDX-License-Identifier: GPL-2.0-or-later
//
// Core-owned output chain, extracted from Amstrad.sv for B6 boundary tests.
// This is the production colour/interlace/mixer/crop path. The motherboard
// owns raw_crt and pixel_vblank; retained menu settings enter independently.
// No framework module is copied or changed
// (hardware observations).
module amstrad_video_output (
    input CLK_VIDEO, ce_16, raw_crt, native_cadence, pixel_vblank, plus_mode,
    input [1:0] mode, scale, ar, integer_scale,
    // Display has one OSD field per machine family. mix is the classic
    // field in color_mix encoding; plus_display is the Plus field's index
    // (Color, Green, Amber, Cyan, White), which has no GA/ASIC palette pair.
    input [2:0] mix, plus_display,
    input [3:0] r4, g4, b4,
    input hs, vs, hbl, vbl,
    input pixel_rate_select, forced_scandoubler, field_in, vcrop_en,
    input [1:0] border_crop, // 0 Full, 1 Narrow, 2 None
    input [11:0] HDMI_WIDTH, HDMI_HEIGHT,
    input HDMI_FREEZE, progress_pix,
    inout [21:0] gamma_bus,
    output CE_PIXEL,
    output [7:0] VGA_R, VGA_G, VGA_B,
    output VGA_HS, VGA_VS, VGA_DE,
    output [1:0] VGA_SL,
    output [12:0] VIDEO_ARX, VIDEO_ARY,
    output reg en270p,

    // B4 phase 2 observation tap: the converted RGB24 and its aligned
    // sync/blanking tuple, before gamma, scandoubling, HQ2x and crop. These
    // are outputs only; nothing downstream of this module reads them, so the
    // displayed picture is identical whether or not a recorder is compiled in.
    //
    // obs_native_cadence reports whether the *selected* settings give one
    // sample per native dot. Raw CRT happens to force the same cadence, but
    // it also changes acquisition geometry, so it is not a way to satisfy the
    // capture profile: an unsupported selection is flagged here rather than
    // normalised away.
    output obs_ce_pix,
    output [7:0] obs_r, obs_g, obs_b,
    output obs_hs, obs_vs, obs_hbl, obs_vbl,
    output obs_field,
    output obs_native_cadence,
    output [7:0] obs_applied_config
);
wire ce_pix;
wire [7:0] B, G, R;
wire HSync, VSync, HBlank, VBlank;

// B6: the applied Raw CRT selection and the raw vertical-blank pixel tag,
// both owned by the motherboard's single applied-mode register.

// Raw CRT forces the core's own post-processing off: native ce_16 (no
// adaptive pixel rate, no HQ2x), no scandoubler, no scanline effect and no
// vertical crop.  The retained OSD settings themselves are untouched and
// come back when a safe mode is selected again.
// Native dot cadence is independent of Raw CRT acquisition/crop bypass.
// V1 retains the existing downstream scanline/scandoubler/crop policy.
wire       hq2x = (scale == 1) & ~(raw_crt | native_cadence);

// The converter's Plus/classic selection also chooses which Display field
// applies, so the colour path and the capture tap always agree on it.
wire [2:0] display_mix = plus_mode ? ((plus_display == 3'd0) ? 3'd0 : plus_display + 3'd1) : mix;

amstrad_video_color video_color (
    .CLK_VIDEO(CLK_VIDEO), .ce_16(ce_16),
    .hq2x(hq2x), .pixel_rate_select(pixel_rate_select & ~(raw_crt | native_cadence)),
    .pixel_vblank(pixel_vblank), .plus_mode(plus_mode),
    .mode(mode), .mix(display_mix), .r4(r4), .g4(g4), .b4(b4),
    .hs(hs), .vs(vs), .hbl(hbl), .vbl(vbl), .ce_pix(ce_pix),
    .R_out(R), .G_out(G), .B_out(B),
    .HSync(HSync), .VSync(VSync), .HBlank(HBlank), .VBlank(VBlank)
);

// Observation tap: retained for verification and regression testing.
// Independently asserted by sim/b6_video_output_test.cpp for B8-6 coverage.
// In particular, obs_native_cadence formalizes the unscaled native (768x273)
// pixel cadence predicate that unscaled screenshot capture validity relies upon.
assign obs_ce_pix = ce_pix;
assign obs_r      = R;
assign obs_g      = G;
assign obs_b      = B;
assign obs_hs     = HSync;
assign obs_vs     = VSync;
assign obs_hbl    = HBlank;
assign obs_vbl    = VBlank;

reg obs_field_r = 1'b0;
always @(posedge CLK_VIDEO) begin
    if (ce_pix) obs_field_r <= field_in;
end
assign obs_field  = obs_field_r;
assign obs_native_cadence = ~raw_crt & (native_cadence | ~(pixel_rate_select | (scale == 2'd1)));
assign obs_applied_config = {plus_mode, display_mix, hq2x, pixel_rate_select, raw_crt, obs_native_cadence};

// The normal filtered raster is 768 dots by about 273 lines, counted in
// native dots from horizontal blanking end and lines from vertical blanking
// end so the same window applies at every adaptive pixel rate. The
// firmware's 640-by-200 paper occupies dots 64..703 and lines 40..239. The
// columns follow from the motherboard's Full window origin, which opens the
// window on the selected source's presented character grid for every
// family (sim video-window-origin-test, asic-r3-position-test); this stage
// delays the mask and the pixel alike. The lines are from a MiSTer 1080p
// capture of BASIC BORDER 3 with the default CRTC programming,
// local/captures/border-crop-20261204/border-narrow-basic-border3.png,
// sha256 7ea16c29b915801d6781602c07219eac52151a352a39c64f9eafbdeb018ca4f6.
// None keeps exactly that window; Narrow keeps a 672-by-216 window centred
// on it, a 16-dot and 8-line margin. The tap above retains the original
// blanking and geometry for capture.
reg [9:0] border_dot = 0;
reg [8:0] border_line = 0;
reg old_hblank = 1'b1;
reg old_vblank = 1'b1;
reg [1:0] border_frame = 2'd0;
reg crop_hblank = 1'b1;
wire crop_none = border_frame[1];
always @(posedge CLK_VIDEO) begin
    if (ce_16) begin
        old_hblank <= hbl;
        old_vblank <= vbl;
        if (hbl) border_dot <= 0;
        else if (!(&border_dot)) border_dot <= border_dot + 1'd1;

        if (vbl) border_line <= 0;
        else if (hbl && !old_hblank && !(&border_line))
            border_line <= border_line + 1'd1;

        if (vbl && !old_vblank) border_frame <= border_crop;
    end

    // Register the mask beside the colour sample. Adaptive and HQ2x CE
    // arrive one clock after the native dot counter has already advanced.
    if (ce_pix) begin
        if (crop_none)
            crop_hblank <= (border_dot < (ce_16 ? 10'd64 : 10'd65)) ||
                           (border_dot >= (ce_16 ? 10'd704 : 10'd705));
        else
            crop_hblank <= (border_dot < (ce_16 ? 10'd48 : 10'd49)) ||
                           (border_dot >= (ce_16 ? 10'd720 : 10'd721));
    end
end

// Raw CRT and CRT response need the full raster. Main passes zero HDMI
// dimensions in Direct Video, which must also keep its original blanking.
wire crop_active = (border_frame != 2'd0) && !raw_crt && !native_cadence && (HDMI_HEIGHT != 0);
wire crop_vblank = crop_none ? (border_line < 9'd40 || border_line >= 9'd240)
                             : (border_line < 9'd32 || border_line >= 9'd248);
wire mixer_hblank = HBlank | (crop_active && crop_hblank);
wire mixer_vblank = VBlank | (crop_active && crop_vblank);

// Raw CRT forces the core's own post-processing off: native ce_16 (no
// adaptive pixel rate, no HQ2x), no scandoubler, no scanline effect and no
// vertical crop.  The retained OSD settings themselves are untouched and
// come back when a safe mode is selected again.

assign VGA_SL = (scale[1] & ~raw_crt) ? scale : 2'b00;

wire [2:0] interlace;
wire       scandoubler_hist;
// Forced scandoubler is disabled at this boundary too: otherwise a framework
// setting could silently resample a selected CRT mode.
wire       scandoubler_en = scandoubler_hist & ~raw_crt;
video_interlace interlace_hist
(
	.clk(CLK_VIDEO),
	.vsync_in(vs),
	.field_in(field_in),
	.scale(scale),
	.forced_scandoubler(forced_scandoubler & ~raw_crt),
	.interlace(interlace),
	.scandoubler(scandoubler_hist)
);

video_mixer #(.LINE_LENGTH(800), .GAMMA(1)) video_mixer
(
	.*,
	.R(R | {8{progress_pix}}),
	.G(G | {8{progress_pix}}),
	.B(B | {8{progress_pix}}),
	.HBlank(mixer_hblank),
	.VBlank(mixer_vblank),
	.VGA_DE(vga_de),
	.freeze_sync(),
	.scandoubler(scandoubler_en)
);

always @(posedge CLK_VIDEO) begin
	en270p <= (HDMI_WIDTH == 1920) && (HDMI_HEIGHT == 1080) && !forced_scandoubler && !scale && !crop_active;
end

wire vga_de;
wire vga_de_cropped;
video_freak video_freak
(
	.*,
	.VGA_DE(vga_de_cropped),
	.VGA_DE_IN(vga_de),

	// 4:3 scaled by the horizontal and vertical fractions of the original
	// capture window, preserving the pixel aspect ratio after cropping.
	// Narrow: 4/3 x 273/768 x 672/216 = 637/432. None: x 640/200 = 91/60.
	.ARX((!ar) ? (!crop_active ? 12'd4 : crop_none ? 12'd91 : 12'd637) : (ar - 1'd1)),
	.ARY((!ar) ? (!crop_active ? 12'd3 : crop_none ? 12'd60 : 12'd432) : 12'd0),
	.CROP_SIZE((en270p & vcrop_en & ~raw_crt) ? 10'd270 : 10'd0),
	.CROP_OFF(0),
	.SCALE(integer_scale)
);

// CROP_SIZE alone is not enough to bypass the crop in Raw CRT: video_freak
// only re-evaluates its crop window on a VSYNC rise, so a raw stream without
// usable VSYNC would hold the previous vde and keep cropping lines that the
// selected mode must pass through.  Take the mixer's DE directly instead.
// Aspect-ratio and integer-scale outputs stay framework-owned either way.
assign VGA_DE = raw_crt ? vga_de : vga_de_cropped;

endmodule
