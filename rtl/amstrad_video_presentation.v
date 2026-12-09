// SPDX-License-Identifier: GPL-2.0-or-later
// Transport the legacy pixel and all of its metadata together, except the
// Plus vertical-blank tag, which leads by one dot (below). The alternative
// Full phase tap already accounts for this two-native-dot presentation delay.
module amstrad_video_presentation (
    input clk,
    input [11:0] rgb_in,
    input [11:0] full_phase_rgb,
    input full_phase_valid,
    input plus_in,
    input [1:0] mode_in,
    input raw_crt_in, native_cadence_in, pixel_vblank_in,
    input field_in, frame_field_in,
    input hs_in, vs_in, hblank_in, vblank_in, progress_in,
    output [11:0] rgb_out,
    output plus_out,
    output [1:0] mode_out,
    output raw_crt_out, native_cadence_out, pixel_vblank_out,
    output field_out, frame_field_out,
    output hs_out, vs_out, hblank_out, vblank_out, progress_out
);
localparam PRESENTATION_CLOCKS = 8; // 64 MHz, four clocks per native dot
localparam [24:0] STARTUP_BLANK = {10'd0, 2'b11, 13'd0};
reg [24:0] history [0:PRESENTATION_CLOCKS-1];
integer slot;
initial begin
    for (slot = 0; slot < PRESENTATION_CLOCKS; slot = slot + 1)
        history[slot] = STARTUP_BLANK;
end

always @(posedge clk) begin : presentation_delay
    integer i;
    history[0] <= {plus_in, mode_in, raw_crt_in, native_cadence_in, pixel_vblank_in,
                   field_in, frame_field_in, hs_in, vs_in, hblank_in, vblank_in,
                   progress_in, rgb_in};
    for (i = 1; i < PRESENTATION_CLOCKS; i = i + 1)
        history[i] <= history[i-1];
end

wire [24:0] pixel = history[PRESENTATION_CLOCKS-1];
wire transported_pixel_vblank;
assign {plus_out, mode_out, raw_crt_out, native_cadence_out, transported_pixel_vblank,
        field_out, frame_field_out, hs_out, vs_out, hblank_out, vblank_out,
        progress_out} = pixel[24:12];
// The Plus vertical-blank tag leads its pixels by one native dot (four
// clocks), at both edges.
// HARDWARE VERIFIED: original CPC 6128 Plus (40489), 2026-12-09, Window-edge
// Probe P2/4-P4/4 (IMG_4442.heic-IMG_4444.heic under
// local/captures/plus-window-20261209-hardware/): a mid-frame Full VBLANK
// (1-line VSYNC at C0=0 of line 112) blanks C0=62 dot 15, 63.0 and 63.1 on
// its first black line. With the 2026-12-08 Open-items P1/6 photo
// (IMG_4435.HEIC, plus-openitems-20261208-hardware/), where the C0=62 dots
// 14-15 code pixel still shows, the first black dot is C0=62 dot 15: one dot
// ahead of the transported tag, the same lead as the 40489 horizontal blank
// (rtl/plus/asic_video.v HORIZONTAL_BLANK_DOTS).
// MODEL LIMIT: the release edge moves with the onset (equal lags); no photo
// resolves the release dot.
// Regressions: sim/plus plus-window-probe (P2-P4), plus-openitems-hardware
// (P1), run/plus_vblank_release_tests.
localparam PLUS_VBLANK_LEAD_CLOCKS = 4;
localparam PIXEL_VBLANK_BIT = 19;
assign pixel_vblank_out = plus_out ?
    history[PRESENTATION_CLOCKS-1-PLUS_VBLANK_LEAD_CLOCKS][PIXEL_VBLANK_BIT] :
    transported_pixel_vblank;
assign rgb_out = full_phase_valid && !hblank_out && !vblank_out ? full_phase_rgb : pixel[11:0];
endmodule
