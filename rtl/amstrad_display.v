// Applied display profile for the single MiSTer stream. Machine timing,
// fetches, interrupts and live video mode stay upstream.
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND). v1.11, Serge Querne (Longshot / Logon System),
// https://shaker.logonsystem.eu
module amstrad_display #(
    parameter ENABLE_CRT_RESPONSE = 0
) (
    input         clk, ce_16, ce_4, reset, sna_load, cpu_grant,
    input   [1:0] sync_filter,
    input         plus_mode,
    input   [1:0] crtc_type,
    input         classic_byte_owner, wrapped_hsync_rearm,
    input         classic_progressive, plus_progressive,
    input         hs_sel, vs_sel, source_field, source_frame_field,
    input         hsync_ga, vsync_ga, vblank_ga,
    input  [11:0] selected_source_rgb,

    output        raw_crt, native_cadence,
    output        hsync, vsync, hblank, vblank, field, frame_field,
    output        pixel_vblank,
    output [11:0] rgb,
    output        full_phase_valid,
    output [11:0] full_phase_rgb,
    output [20:0] ssm_sync_observation
);

localparam [1:0] FULL = 2'd0, RAW_CRT = 2'd2, RESPONSE = 2'd3;

// Only the applied profile drives the stream. SSM keeps the original request
// even when the build maps the reserved setting to Full.
wire [1:0] sync_filter_req = !ENABLE_CRT_RESPONSE && sync_filter == RESPONSE ? FULL : sync_filter;
reg  [1:0] sync_filter_applied;
wire full = sync_filter_applied == FULL;
wire crt_response_active = ENABLE_CRT_RESPONSE && sync_filter_applied == RESPONSE;
assign raw_crt = sync_filter_applied == RAW_CRT;
assign native_cadence = raw_crt | crt_response_active;
wire [15:0] filter_sync_observation;
assign ssm_sync_observation = {1'b0, filter_sync_observation, sync_filter_applied, sync_filter};

wire acquisition_hsync, acquisition_vsync, acquisition_hblank, acquisition_vblank;
wire crt_hs_aligned, crt_vs_aligned, crt_hbl_aligned, crt_vbl_aligned;
wire crt_vs_acquisition, crt_vbl_acquisition, crt_synthetic_busy;

// CPU grant gates the profile transfer only. Reset applies the request even
// if the live and delayed rasters never reach a common blanking window.
// V1 needs both rasters vertically blank. For Full and Raw pixels, also
// wait for both VS pulses to finish and both horizontal blanks to clear.
// Both HS pins can be low between the live and delayed copies of one pulse.
// Raw CRT uses independent sync, so it keeps the vertical blank rule alone.
wire response_transition = crt_response_active || (ENABLE_CRT_RESPONSE && sync_filter_req == RESPONSE);
wire filtered_sync_idle = !(acquisition_hblank || crt_hbl_aligned ||
                            acquisition_vsync || crt_vs_acquisition);
wire response_window = crt_vbl_acquisition &&
                       (raw_crt || sync_filter_req == RAW_CRT || filtered_sync_idle);
wire sync_filter_commit = (sync_filter_applied != sync_filter_req) &
                          acquisition_vblank & cpu_grant & ~crt_synthetic_busy &
                          (~response_transition | response_window);

always @(posedge clk) begin
    if (reset || sync_filter_commit) sync_filter_applied <= sync_filter_req;
end

// Timing belongs to {Plus, type}. Full pixel history belongs to the RGB
// source alone. Ignore old pixels as soon as the owner changes, even before
// the clocked clear. The filter clears only its horizontal context.
reg [2:0] filter_h_owner;
reg rgb_owner;
initial rgb_owner = 0;
always @(posedge clk) begin
    filter_h_owner <= {plus_mode, crtc_type};
    rgb_owner <= plus_mode;
end
wire filter_h_owner_changed = filter_h_owner != {plus_mode, crtc_type};
wire rgb_owner_match = rgb_owner == plus_mode;
wire context_clear = reset | sna_load | sync_filter_commit;
wire filter_h_clear = context_clear | filter_h_owner_changed;
wire crt_pixel_invalidate = context_clear | ~rgb_owner_match;

wire hsync_filtered, vsync_filtered, hblank_filtered, vblank_filtered;
wire crtc_shift, crtc_extra_byte, crtc_start_gen, crtc_end_gen, crt_source_missing;
crt_filter crt_filter
(
    .CLK(clk),
    .CE_4(ce_4),
    .HSYNC_I(hs_sel),
    .VSYNC_I(vs_sel),
    .H_CONTEXT_CLEAR(filter_h_clear),
    .BYTE_PHASE_RECOVERY(classic_byte_owner && full),
    .WRAPPED_HSYNC_REARM(wrapped_hsync_rearm),
    .HSYNC_O(hsync_filtered),
    .VSYNC_O(vsync_filtered),
    .HBLANK(hblank_filtered),
    // The live-blanking extension is not an output policy. The filter keeps
    // it as a diagnostic with its own test.
    .HBLANK_LIVE(),
    .VBLANK(vblank_filtered),
    .SHIFT(crtc_shift),
    .EXTRA_BYTE(crtc_extra_byte),
    .START_GEN(crtc_start_gen),
    .END_GEN(crtc_end_gen),
    .SOURCE_MISSING(crt_source_missing),
    .SYNC_OBSERVATION(filter_sync_observation)
);

// Full window origin, one rule for every video source. crt_filter anchors on
// the filtered HSYNC rise and opens the 768-dot window on a character edge,
// counting in 4-dot steps. At R3=14 that edge is 16 dots after the raw HSYNC
// fall. Other pulse widths move the fall by whole characters. The origin does
// not change with the mode.
//
// The 40010 Mode 0/1 grid is 16 dots after C0 at the RGB/HBLANK pair here.
// Firmware Mode 1 paper spans dots 64..703. R2=50, R1=48 fills all 768 dots
// in Modes 0 and 1. Both Mode 2 edges lead by one dot (ACCC §9.1 p.48), which
// leaves border at x=767 on that overscan line.
//
// Type 4 keeps its 40226 origin. The Plus needs one extra dot to exclude the
// last dot of the hidden character; the credits of the demo pHx and programs
// with very short lines (RVI) show it.
//
// Delay the whole filtered tuple for selection, commit and CRT response. Like
// crt_filter, the delay ignores reset, so a reset still commits outside Full
// VBLANK. Tests: video-window-origin-test, asic-r3-position-test.
wire [3:0] filtered_tuple = {hsync_filtered, vsync_filtered, hblank_filtered, vblank_filtered};
reg  [3:0] filtered_tuple_q;
initial filtered_tuple_q = 4'b0011;
always @(posedge clk) if (ce_16) filtered_tuple_q <= filtered_tuple;
assign {acquisition_hsync, acquisition_vsync, acquisition_hblank, acquisition_vblank} =
    plus_mode ? filtered_tuple_q : filtered_tuple;

// Raw vertical blank as pixel metadata, sampled on the native dot enable
// beside its pixel. amstrad_video_color delays it with the converted pixel,
// so it cannot black out a neighbour. Plus needs it in Full too, because its
// renderer handles only the horizontal blank. Classic Full gets vertical
// blank from the Gate Array DAC path.
reg source_pixel_vblank;
always @(posedge clk) begin
    if (reset) source_pixel_vblank <= 1'b0;
    else if (ce_16) source_pixel_vblank <= (plus_mode | ~full) & vblank_ga;
end

// Full alone uses SHIFT and the complete-pulse extra byte. Its phase
// detector tracks the live (pre-receiver) blank and VS even while clearing.
wire rgb_context_clear = crt_pixel_invalidate | ~full;
wire full_timing_clear = filter_h_clear || (!plus_mode && !classic_byte_owner) || !full;
wire full_source_vblank, byte_vblank;
wire [11:0] full_source_rgb, byte_rgb;
wire rgb_correction;

full_video_transport full_transport (
    .clk(clk), .ce_16(ce_16),
    .rgb_context_clear(rgb_context_clear), .timing_clear(full_timing_clear),
    .crt_source_missing(crt_source_missing),
    .hs_sel(hs_sel),
    .profile_hblank(raw_crt ? hs_sel : acquisition_hblank),
    .profile_vsync(raw_crt ? vsync_ga : acquisition_vsync),
    .crtc_start_gen(crtc_start_gen), .crtc_end_gen(crtc_end_gen),
    .crtc_extra_byte(crtc_extra_byte), .crtc_shift(crtc_shift),
    .selected_source_rgb(selected_source_rgb), .source_pixel_vblank(source_pixel_vblank),
    .full_source_rgb(full_source_rgb), .full_source_vblank(full_source_vblank),
    .rgb_correction_active(rgb_correction), .byte_rgb(byte_rgb), .byte_vblank(byte_vblank),
    .full_phase_valid(full_phase_valid), .full_phase_rgb(full_phase_rgb)
);

wire [11:0] crt_rgb;
wire crt_raw_vblank;
wire crt_hs, crt_vs, crt_hbl, crt_vbl, crt_field, crt_frame_field;
wire crt_field_aligned, crt_frame_field_aligned;
// Optional CRT response renderer. Nothing upstream uses its output, and its
// history is compiled out when disabled. When enabled, it carries both field
// tags and the complete filtered tuple all the time, even when mode 3 is
// inactive or the RGB history is invalid.
generate
if (ENABLE_CRT_RESPONSE) begin : g_crt_response
    crt_response crt_response (
        .clk(clk), .ce_16(ce_16), .reset(reset),
        .context_clear(sna_load | sync_filter_commit), .owner(plus_mode),
        .ga_hs(hsync_ga), .ga_vs(vsync_ga), .source_missing(crt_source_missing),
        .rgb12(selected_source_rgb), .raw_vblank(source_pixel_vblank),
        .hs(acquisition_hsync), .vs(acquisition_vsync), .hblank(acquisition_hblank), .vblank(acquisition_vblank),
        .field(source_field), .frame_field(source_frame_field),
        .rgb12_out(crt_rgb), .raw_vblank_out(crt_raw_vblank), .available(),
        .hs_out(crt_hs), .vs_out(crt_vs), .hblank_out(crt_hbl), .vblank_out(crt_vbl),
        .field_out(crt_field), .frame_field_out(crt_frame_field)
    );
end else begin : g_no_crt_response
    assign crt_rgb = 12'd0;
    assign crt_raw_vblank = 1'b1;
    assign {crt_hs, crt_vs, crt_hbl, crt_vbl, crt_field, crt_frame_field} = 6'd0;
end
endgenerate

reg [5:0] crt_tuple_alignment [0:3];
integer crt_align_i;
// The renderer holds RGB until the next native converter edge. Raw pixels
// also crosses that converter, so the relative lag of RGB is 516 clocks. Add
// one native dot to all six timing tags to keep the same common lag. The
// transport keeps running through every reset and context clear, like the
// receiver.
always @(posedge clk) begin
    crt_tuple_alignment[0] <= {crt_hs,crt_vs,crt_hbl,crt_vbl,crt_field,crt_frame_field};
    for (crt_align_i=1; crt_align_i<4; crt_align_i=crt_align_i+1)
        crt_tuple_alignment[crt_align_i] <= crt_tuple_alignment[crt_align_i-1];
end
assign {crt_hs_aligned,crt_vs_aligned,crt_hbl_aligned,crt_vbl_aligned,
        crt_field_aligned,crt_frame_field_aligned} = crt_tuple_alignment[3];

// Only progressive Type 0 can recover from absent sync. Progressive Plus
// can also recover vertical timing while horizontal sync is present.
generate
if (ENABLE_CRT_RESPONSE) begin : g_crt_response_vertical
    crt_response_vertical acquisition (
        .clk(clk), .ce_16(ce_16), .reset(context_clear),
        .owner_changed(filter_h_owner_changed),
        .enable(crt_response_active &&
                (classic_progressive || (plus_mode && plus_progressive))),
        .allow_sync_absence(classic_progressive),
        .source_missing(crt_source_missing), .raw_hs(hs_sel),
        .raw_vs(vs_sel), .ga_vs(vsync_ga),
        .hs(crt_hs_aligned), .vs(crt_vs_aligned),
        .hblank(crt_hbl_aligned), .vblank(crt_vbl_aligned),
        .acq_vs(crt_vs_acquisition), .acq_vblank(crt_vbl_acquisition),
        .synthetic_busy(crt_synthetic_busy)
    );
end else begin : g_no_crt_response_vertical
    assign crt_vs_acquisition = crt_vs_aligned;
    assign crt_vbl_acquisition = crt_vbl_aligned;
    assign crt_synthetic_busy = 1'b0;
end
endgenerate

// A fixed DE keeps R2.JIT effects in the picture without moving scaler
// geometry. Full and Raw pixels share acquisition. Raw CRT takes GA sync,
// raw CRTC horizontal blank and GA vertical blank. The receiver delays both
// field tags along with the acquisition tuple.
wire [3:0] live_timing = {acquisition_hsync, acquisition_vsync, acquisition_hblank, acquisition_vblank};
wire [3:0] raw_timing = {hsync_ga, vsync_ga, hs_sel, vblank_ga};
wire [3:0] response_timing = {crt_hs_aligned, crt_vs_acquisition, crt_hbl_aligned, crt_vbl_acquisition};

// HARDWARE VERIFIED [ASIC-BOARD-VBLANK-RELEASE]: on the Plus, colour returns
// right after the 26th Gate Array HSYNC fall that ends the vertical blank
// (ACCC §16.2.3 p.167), with no extra hold and no added lag. The onset dot is
// VID-PLUS-VBLANK-LEAD, in amstrad_video_presentation.v. Full carries the tag
// through the same transport as its pixel.
wire [12:0] live_pixel = rgb_correction && rgb_owner_match ?
    {byte_vblank, byte_rgb} : {full_source_vblank, full_source_rgb};
wire [12:0] response_pixel = {crt_raw_vblank | crt_pixel_invalidate, crt_rgb};

assign {hsync, vsync, hblank, vblank, field, frame_field, pixel_vblank, rgb} =
    crt_response_active ? {response_timing, crt_field_aligned, crt_frame_field_aligned, response_pixel} :
                          {raw_crt ? raw_timing : live_timing, source_field, source_frame_field, live_pixel};

endmodule
