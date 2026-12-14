// Full filter presentation only. Classic SHIFT delays the Gate Array's RGB
// by a byte; Plus HS to the DAC can lag raw HS by a byte. Neither the
// corrected aperture nor the pixel history clocks the CRTC, memory arbiter,
// sync shaper or interrupt counter.
//
// Timing reference: Amstrad CPC CRTC Compendium v1.11, Serge Querne
// (Longshot / Logon System), https://shaker.logonsystem.eu (CC BY-NC-ND 4.0).
module full_video_transport (
    input         clk, ce_16,
    input         rgb_context_clear, timing_clear, crt_source_missing,
    input         hs_sel, profile_hblank, profile_vsync,
    input         crtc_start_gen, crtc_end_gen, crtc_extra_byte,
    input         crtc_shift, post_source_shift, aperture_de, wrap_display_at_rise,
    input  [11:0] selected_source_rgb,
    input         source_pixel_vblank,
    output [11:0] full_source_rgb,
    output        full_source_vblank,
    output        full_video_hs,
    output        rgb_correction_active,
    output [11:0] byte_rgb,
    output        byte_vblank,
    output        full_phase_valid,
    output [11:0] full_phase_rgb
);

// French ACCC v1.11 §14.4 pp.134–135. Pair the filter's start and end
// toggles with one complete raw pulse before using the eight-dot tap.
// A restored pulse already in progress has no observed start.
// The history holds native source pixels with their vertical-blank tag:
// eight taps for SHIFT, then fourteen for the extra byte and the D6 phase
// taps.
localparam [4:0] SHIFT_TAPS = 5'd8;
localparam FULL_RGB_TAPS = SHIFT_TAPS + 14;
reg [12:0] full_rgb_history [0:FULL_RGB_TAPS-1];
reg rgb_sampled, rgb_old_hs;
reg rgb_raw_open, rgb_raw_fell, rgb_start_owned;
reg rgb_start_seen, rgb_end_seen, rgb_correction;
initial begin
    rgb_sampled = 0;
    rgb_old_hs = 0;
    rgb_raw_open = 0;
    rgb_raw_fell = 0;
    rgb_start_owned = 0;
    rgb_start_seen = 0;
    rgb_end_seen = 0;
    rgb_correction = 0;
end
wire rgb_raw_rise = ~rgb_old_hs & hs_sel;
wire rgb_raw_fall = rgb_old_hs & ~hs_sel;
wire rgb_new_start = rgb_start_seen != crtc_start_gen;
wire rgb_new_end = rgb_end_seen != crtc_end_gen;
integer rgb_i;
always @(posedge clk) begin
    if (rgb_context_clear) begin
        for (rgb_i = 0; rgb_i < FULL_RGB_TAPS; rgb_i = rgb_i + 1)
            full_rgb_history[rgb_i] <= 13'd0;
        rgb_sampled <= 0;
        rgb_old_hs <= hs_sel;
        rgb_raw_open <= 0;
        rgb_raw_fell <= 0;
        rgb_start_owned <= 0;
        rgb_start_seen <= crtc_start_gen;
        rgb_end_seen <= crtc_end_gen;
        rgb_correction <= 0;
    end else begin
        if (ce_16) begin
            // Both owners publish their new pixel on this edge. Sample the
            // preceding complete pixel; slot7 is exactly eight M2 dots old.
            full_rgb_history[0] <= {source_pixel_vblank, selected_source_rgb};
            for (rgb_i = 1; rgb_i < FULL_RGB_TAPS; rgb_i = rgb_i + 1)
                full_rgb_history[rgb_i] <= full_rgb_history[rgb_i-1];
        end
        rgb_old_hs <= hs_sel;
        rgb_start_seen <= crtc_start_gen;
        rgb_end_seen <= crtc_end_gen;
        if (!rgb_sampled) begin
            // First clean observation is a baseline, not a restored-HS rise.
            rgb_sampled <= 1;
            rgb_raw_open <= 0;
            rgb_raw_fell <= 0;
            rgb_start_owned <= 0;
            rgb_correction <= 0;
        end else begin
            if (rgb_raw_rise) begin
                rgb_raw_open <= 1;
                rgb_raw_fell <= 0;
                rgb_start_owned <= 0;
            end
            if (rgb_new_start)
                rgb_start_owned <= rgb_raw_open | rgb_raw_rise;
            if (rgb_raw_fall) begin
                rgb_raw_fell <= rgb_raw_open;
                rgb_raw_open <= 0;
            end
            if (rgb_new_end) begin
                rgb_correction <= ~rgb_new_start & rgb_start_owned &
                    (rgb_raw_fell | (rgb_raw_fall & rgb_raw_open)) & crtc_extra_byte;
                rgb_start_owned <= 0;
                rgb_raw_fell <= 0;
            end
        end
    end
end
assign rgb_correction_active = rgb_correction;

// French ACCC v1.11 §14.4 pp.134–135: a one-character wider shaped sync
// moves the whole rendered line on the monitor by eight Pixel-M2. Full SHIFT
// models that monitor displacement, so it delays the complete source RGB
// after the video chip: the Gate Array, the Type 2 and 40226 renderers, or
// the Plus ASIC. Bitmap, sprites, splits, soft scroll, palette writes, mode
// changes and DAC blank keep their native relation, and the video chip
// receives the native (byte, DE) stream. The Plus vertical-blank tag rides
// in the same history, so it stays with its pixels. One byte is eight 16 MHz
// dots in every mode.
// SHIFT is classified when the filter sees the HS fall, about four dots
// after the raw fall, and the filter clears it transiently inside the
// pulse. Hold the select from the raw rise to that classification and take
// the classified value there. A change elsewhere waits for eight black
// source dots. That keeps the direct tap to repeating or dropping black;
// the extra-byte and D6 taps reach further back and can drop up to eight
// coloured dots on such a switch. All consumers read one history, so a
// switch moves them together.
// MODEL LIMIT (B26): the ACCC calls the 5/6 displacement less precise than
// 4/5; eight dots is the existing Full choice, not a measured magnitude.
// A width change switches at the classification, after the GA has released
// the HS blank, so up to two native dots at the band edge repeat or drop.
// Without HS the select normally keeps the last classified SHIFT (B6
// dynamic "missing" trace). After a long loss the filter's fallback sync
// can still classify and switch outside black, and a masked raw fall can
// hold the old select until the next admitted pulse. No hardware
// observation covers these cases; left unhandled as rare (AGENTS.md).
reg [SHIFT_TAPS-2:0] source_black_history;
reg source_shift;
initial begin
    source_black_history = 0;
    source_shift = 0;
end
wire source_black = selected_source_rgb == 12'd0;
wire source_quiet = source_black && &source_black_history;
wire source_shift_hold = rgb_raw_rise | rgb_raw_open | rgb_raw_fell;
always @(posedge clk) begin
    if (rgb_context_clear) begin
        source_black_history <= 0;
        source_shift <= 0;
    end else begin
        if (ce_16)
            source_black_history <= {source_black_history[SHIFT_TAPS-3:0], source_black};
        if (rgb_new_end || (ce_16 && source_quiet && !source_shift_hold))
            source_shift <= post_source_shift && crtc_shift;
    end
end
// Like rgb_correction, the taps follow the registered select. The direct
// source bypasses the old history on a context or owner change before its
// clear, as it did without SHIFT.
wire [4:0] source_shift_taps = source_shift ? SHIFT_TAPS : 5'd0;
assign {full_source_vblank, full_source_rgb} = source_shift && !rgb_context_clear ?
    full_rgb_history[SHIFT_TAPS-1] : {source_pixel_vblank, selected_source_rgb};
assign {byte_vblank, byte_rgb} = full_rgb_history[5'd7 + source_shift_taps];

// MODEL LIMIT (B26): The Full presentation origin on original D6 alternates
// with completed ordinary four- and five-character HS pulses. A stable pair
// shares a width-based center. An earlier rise adds the corresponding eight
// dots on alternating 63/65-character intervals. Stock establishes coherent
// text. The signed per-line phase is reconstructed from peer and native
// caller replays. Keep this display policy outside the raw timing paths.
localparam [1:0] PHASE_PERIOD_OTHER = 2'd0;
localparam [1:0] PHASE_PERIOD_NOMINAL = 2'd1;
localparam [1:0] PHASE_PERIOD_EARLY = 2'd2;
localparam [1:0] PHASE_PERIOD_LATE = 2'd3;
reg [12:0] phase_raw_age;
reg [1:0] phase_period, phase_previous_period, phase_older_period;
reg [8:0] phase_previous_width, phase_older_width, phase_oldest_width;
reg [2:0] phase_recent_mix;
reg phase_old_vsync, phase_old_hblank;
reg phase_pending_valid, phase_line_valid;
reg [3:0] phase_pending_delay, phase_line_delay;
initial begin
    phase_raw_age = 0;
    phase_period = PHASE_PERIOD_OTHER;
    phase_previous_period = PHASE_PERIOD_OTHER;
    phase_older_period = PHASE_PERIOD_OTHER;
    phase_previous_width = 0;
    phase_older_width = 0;
    phase_oldest_width = 0;
    phase_recent_mix = 0;
    phase_old_vsync = 0;
    phase_old_hblank = 0;
    phase_pending_valid = 0;
    phase_line_valid = 0;
    phase_pending_delay = 0;
    phase_line_delay = 0;
end

// One character spans 64 system clocks. Keep the full rise interval
// until the fall so an overlong pulse cannot alias a short one.
localparam [12:0] CHAR_CLOCKS = 13'd64;
localparam [12:0] WIDTH_LIMIT = 5 * CHAR_CLOCKS + 16;
wire [1:0] phase_measured_period =
    phase_raw_age == 64 * CHAR_CLOCKS ? PHASE_PERIOD_NOMINAL :
    phase_raw_age == 63 * CHAR_CLOCKS ? PHASE_PERIOD_EARLY :
    phase_raw_age == 65 * CHAR_CLOCKS ? PHASE_PERIOD_LATE : PHASE_PERIOD_OTHER;

// Accept the first 16 clocks at or after four or five characters. A stable width
// must repeat exactly, including the fractional character.
function ordinary_width(input [8:0] width);
    ordinary_width = (width[8:6] == 4 || width[8:6] == 5) && width[5:4] == 0;
endfunction
wire [8:0] phase_width = phase_raw_age[8:0];
wire phase_mixed_width = phase_width[8:6] != phase_previous_width[8:6];
wire phase_ordinary_pair = phase_raw_age < WIDTH_LIMIT &&
                           ordinary_width(phase_width) && ordinary_width(phase_previous_width) &&
                           phase_width == phase_older_width && phase_previous_width == phase_oldest_width &&
                           (phase_mixed_width || phase_width == phase_previous_width);

// A steady train and a two-line alternation both repeat two lines
// back. Only mixed-width pulses admit a short/long interval pair.
wire phase_repeating = phase_period == phase_older_period;
wire phase_steady_rise = phase_period == PHASE_PERIOD_NOMINAL &&
                         phase_previous_period == PHASE_PERIOD_NOMINAL;
wire phase_early_rise = phase_period == PHASE_PERIOD_EARLY &&
                        phase_previous_period == PHASE_PERIOD_LATE;
wire phase_late_rise = phase_period == PHASE_PERIOD_LATE &&
                       phase_previous_period == PHASE_PERIOD_EARLY;
wire phase_matching_pair = phase_ordinary_pair && phase_repeating &&
                           (phase_steady_rise || (phase_mixed_width && (phase_early_rise || phase_late_rise)));
// The 640-clock reference centers two five-character pulses. Add 32 clocks
// for the common transport, then convert the budget to signed native dots.
// The qualified range consumes at most fourteen history taps after SHIFT.
wire [9:0] phase_width_budget = 10'd672 - {1'b0, phase_width} - {1'b0, phase_previous_width};
wire [3:0] phase_tap = phase_width_budget[7:4] + (phase_early_rise && phase_repeating ? 4'd8 : 4'd0);

always @(posedge clk) begin
    phase_old_vsync <= profile_vsync;
    phase_old_hblank <= profile_hblank;
    if (timing_clear || crt_source_missing) begin
        phase_raw_age <= 0;
        phase_period <= PHASE_PERIOD_OTHER;
        phase_previous_period <= PHASE_PERIOD_OTHER;
        phase_older_period <= PHASE_PERIOD_OTHER;
        phase_previous_width <= 0;
        phase_older_width <= 0;
        phase_oldest_width <= 0;
        phase_recent_mix <= 0;
        phase_pending_valid <= 0;
        phase_pending_delay <= 0;
        phase_line_valid <= 0;
        phase_line_delay <= 0;
    end else begin
        if (profile_vsync && !phase_old_vsync)
            phase_recent_mix <= {phase_recent_mix[1:0], 1'b0};
        if (rgb_raw_rise) begin
            phase_older_period <= phase_previous_period;
            phase_previous_period <= phase_period;
            phase_period <= phase_measured_period;
            phase_raw_age <= 1;
        end else if (!(&phase_raw_age)) begin
            phase_raw_age <= phase_raw_age + 1'b1;
        end

        if (profile_hblank && !phase_old_hblank) phase_pending_valid <= 0;
        if (rgb_raw_fall) begin
            phase_oldest_width <= phase_older_width;
            phase_older_width <= phase_previous_width;
            phase_previous_width <= phase_raw_age < WIDTH_LIMIT ? phase_width : 9'd0;
            if (profile_hblank) begin
                phase_pending_valid <= phase_matching_pair && ((|phase_recent_mix) || phase_mixed_width);
                phase_pending_delay <= phase_tap;
                // Only a mixed fall usable in blanking can seed the recent
                // history that qualifies subsequent steady-width lines.
                if (phase_matching_pair && phase_mixed_width) phase_recent_mix[0] <= 1;
            end
        end
        if (!profile_hblank && phase_old_hblank) begin
            phase_line_valid <= phase_pending_valid;
            phase_line_delay <= phase_pending_delay;
            phase_pending_valid <= 0;
        end
    end
end

assign full_phase_valid = phase_line_valid && !timing_clear;
wire [12:0] phase_history_pixel =
    full_rgb_history[{1'b0, phase_line_delay} - 5'd1 + source_shift_taps];
assign full_phase_rgb = phase_line_delay == 0 ? full_source_rgb : phase_history_pixel[11:0];

// The native Gate Array blacks out on raw CRTC HS (French ACCC v1.11
// §14.3 p.134). Plus byte transport can put the raster eight dots behind it.
// Align the DAC aperture when the pulse begins inside Plus display.
// aperture_de describes the incoming raster at the rise. The CRTC owns
// display eligibility and the separate prediction of display across wrap.
// Keep the classification through the fall, including R2 restarts while
// HS stays high. The original pins continue to drive CRTC and timing consumers.
reg full_aperture_shift;
reg [7:0] full_aperture_history;
initial begin
    full_aperture_shift = 0;
    full_aperture_history = 0;
end
wire full_aperture_at_rise = crtc_shift && (aperture_de || wrap_display_at_rise);
wire full_aperture_delayed = hs_sel &&
    (rgb_raw_rise ? full_aperture_at_rise : full_aperture_shift);
assign full_video_hs = timing_clear ? hs_sel :
    ((hs_sel && !full_aperture_delayed) || full_aperture_history[7]);
always @(posedge clk) begin
    if (timing_clear) begin
        full_aperture_shift <= 0;
        full_aperture_history <= 0;
    end else begin
        if (rgb_raw_rise) full_aperture_shift <= full_aperture_at_rise;
        if (ce_16) full_aperture_history <= {full_aperture_history[6:0], full_aperture_delayed};
    end
end

endmodule
