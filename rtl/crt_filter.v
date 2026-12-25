//------------------------------------------------------------------------------
//
// Extracted to separate entity, converted to verilog, optimized and tweaked
// (c) 2018 Sorgelig
//
//------------------------------------------------------------------------------
//
//    {@{@{@{@{@{@
//  {@{@{@{@{@{@{@{@  This code is covered by CoreAmstrad synthesis r005
//  {@    {@{@    {@  A core of Amstrad CPC 6128 running on MiST-board platform
//  {@{@{@{@{@{@{@{@
//  {@  {@{@{@{@  {@  CoreAmstrad is implementation of FPGAmstrad on MiST-board
//  {@{@        {@{@   Contact : renaudhelias@gmail.com
//  {@{@{@{@{@{@{@{@   @see http://code.google.com/p/mist-board/
//    {@{@{@{@{@{@     @see FPGAmstrad at CPCWiki
//
//------------------------------------------------------------------------------

// https://sourceforge.net/p/jemu/code/HEAD/tree/JEMU/src/jemu/system/cpc/GateArray.java
//
// Technical information sourced from the "Amstrad CPC CRTC Compendium" by
// Longshot (CC BY-NC-ND). Sync width, displacement and blanking rules follow
// v1.11, Serge Querne (Longshot / Logon System), https://shaker.logonsystem.eu

// altera message_off 10027

// Regular display sync from the CRTC pins.
//
// Decisions are made on CE_4. A tick is a quarter of a character, so an
// ordinary line has 256 ticks. Each part below owns its registers and the
// others read them:
//
//   source       notices missing HSYNC and supplies a replacement
//   admission    drops pulses that follow another one too closely
//   line time    the line period and the position within the line
//   retrace      keeps that position through a burst of early retrace pulses
//   phase        where steady pulses sit around the line origin
//   early window follows pulses that settle well ahead of the origin
//   HSYNC_O      makes one 16-tick pulse per line from those positions
//   SHIFT        the byte displacement of the picture
//   vertical     VSYNC_O, counted in lines from the origin alone
//   blanking     HBLANK and VBLANK, counted from HSYNC_O and VSYNC_O
//
// A name ending in _now is the value after the current tick. "pos" is the
// position of the current tick, and line_pos that of the previous one.
module crt_filter
(
    input             CLK,
    input             CE_4,
    input             HSYNC_I,
    input             VSYNC_I,
    input             H_CONTEXT_CLEAR,
    input             BYTE_PHASE_RECOVERY,
    input             WRAPPED_HSYNC_REARM,
    output reg        HSYNC_O,
    output reg        VSYNC_O,
    output reg        HBLANK,
    output reg        VBLANK,
    output            SHIFT,
    output reg        EXTRA_BYTE,
    output reg        START_GEN,
    output reg        END_GEN,
    // Passive acquisition state for the debug trace. The display appends
    // the applied and requested profiles in the low four bits.
    output            SOURCE_MISSING,
    output     [15:0] SYNC_OBSERVATION
);

localparam [8:0] CHECKPOINT   = 9'd8;     // the vertical part samples here
localparam [8:0] NOMINAL_FALL = 9'd24;    // end of a pulse that starts there
localparam [4:0] PULSE_TICKS  = 5'd16;
localparam [8:0] MIN_PERIOD   = 9'd32;    // shorter periods are not a raster
localparam [8:0] MIN_FIELD    = 9'd260;   // lines before another VSYNC counts

//------------------------------------------------------------------------------
// State
//------------------------------------------------------------------------------

// Raw pins at the previous tick. A new context takes VSYNC as already high,
// so it cannot start on a pulse whose rise it has not seen.
reg        hs_q, vs_q, vs_seen;

// Source
reg [15:0] idle_ticks;      // since the last raw rise
reg [10:0] spare_period;    // raw period minus one, 0 until learned
reg [10:0] spare_count;
reg        spare_hs;
reg        absent;          // HSYNC went missing since the last VSYNC
reg        no_hsync;        // the replacement drives the line

// Admission
reg        hs_masked;
reg  [8:0] pulse_ticks;     // width of an open pulse, then time since its fall
reg        hint_low, hint_held;
reg        line_hs_q;
reg        line_real;       // the open pulse has come from the pin all along

// Line time
reg  [8:0] line_pos;
reg  [8:0] line_period;
reg  [9:0] span;            // ticks over two lines, to learn the period
reg  [1:0] trained;         // admitted rises since VSYNC, 3 once learned
reg        rise_in_vs;      // VSYNC at the last admitted rise
reg        on_origin;       // the open pulse rose at the line origin

// Retrace
localparam [1:0] IDLE = 2'd0, WATCH = 2'd1, TRIAL = 2'd2, HELD = 2'd3;
reg  [1:0] retrace;
reg  [2:0] burst_ticks;     // width of the last raw pulse, 0 if not seen whole
reg  [8:0] held_pos;        // the position without the anchor on trial

// Phase
reg  [9:0] since_rise;      // ticks since the last admitted rise
reg  [8:0] anchor_period;   // line period when the origin was anchored
reg        anchor_new;      // ... not recorded yet
reg        phase_ref;       // every rise since the anchor was near the origin
reg        midpoint_ref;    // the anchor belongs to this context
reg        pair_open, pair_short;
reg        next_midpoint, midpoint;
reg  [4:0] next_offset, offset;     // signed ticks, applied at the origin
reg        edge_hold;
reg  [8:0] fall_pos;

// Early window
reg        early_live;
reg  [8:0] early_rise;      // where HSYNC_O rises, 8 ticks after the pulses
reg  [1:0] early_count;     // complete pulses in a row at one early position
reg        early_repeat;    // the open pulse may be another one
reg        early_far;       // the open pulse is outside the window

// HSYNC_O
reg  [4:0] pulse_left;      // rest of a pulse that started before its place
reg        served;          // skip the ordinary place, this line has its pulse

// SHIFT
reg        byte_shift, byte_invert;
reg        masked_primary, recovered_shift;

// Vertical
reg        line_gate;       // line clock for the vertical blank
reg        vs_line;         // VSYNC at the last checkpoint
reg  [8:0] vs_age;          // lines since a VSYNC was accepted
reg  [1:0] vs_lines;        // lines into the accepted VSYNC, 3 when done
reg  [8:0] vs_left;         // rest of a VSYNC of one line, all ones if none
reg        vs_rejecting, vs_rejected;
reg        short_due, short_open, short_done;

// Blanking
reg        hsync_q, line_gate_q, vsync_q;
reg  [8:0] hborder, vborder;

initial begin
    {hs_q, vs_q, vs_seen} = 0;
    {idle_ticks, spare_period, spare_count, spare_hs, absent, no_hsync} = 0;
    {hs_masked, pulse_ticks, hint_low, hint_held, line_hs_q, line_real} = 0;
    {line_pos, line_period, span, trained, rise_in_vs, on_origin} = 0;
    {retrace, burst_ticks, held_pos} = 0;
    since_rise = 10'h3ff;
    {anchor_period, anchor_new, phase_ref, midpoint_ref} = 0;
    {pair_open, pair_short, next_midpoint, midpoint, next_offset, offset} = 0;
    {edge_hold, fall_pos} = 0;
    {early_live, early_rise, early_count, early_repeat, early_far} = 0;
    {pulse_left, served} = 0;
    {byte_shift, byte_invert, masked_primary, recovered_shift} = 0;
    {line_gate, vs_line, vs_age, vs_lines} = 0;
    vs_left = 9'h1ff;
    {vs_rejecting, vs_rejected, short_due, short_open, short_done} = 0;
    {hsync_q, line_gate_q, vsync_q, hborder, vborder} = 0;
    {HSYNC_O, VSYNC_O, HBLANK, VBLANK, EXTRA_BYTE, START_GEN, END_GEN} = 0;
end

assign SOURCE_MISSING = no_hsync;
assign SYNC_OBSERVATION = {trained, on_origin, hs_masked, no_hsync, SHIFT, byte_invert, line_period};

wire raw_rise = HSYNC_I && !hs_q;
wire raw_fall = !HSYNC_I && hs_q;
wire vs_start = VSYNC_I && !vs_seen;
wire vs_end   = !VSYNC_I && vs_seen;
always @(posedge CLK) begin
    if (CE_4) begin
        hs_q <= HSYNC_I;
        vs_q <= VSYNC_I;
    end
    if (H_CONTEXT_CLEAR) vs_seen <= 1'b1;
    else if (CE_4)       vs_seen <= VSYNC_I;
end

//------------------------------------------------------------------------------
// Source. HSYNC counts as missing after 65535 ticks without a rise. The
// replacement repeats the last raw period. VSYNC confirms the loss or the
// return, and starts learning again.
//------------------------------------------------------------------------------

wire spare_known = spare_period != 0;
always @(posedge CLK) if (CE_4) begin
    if (raw_rise)             idle_ticks <= 0;
    else if (!(&idle_ticks))  idle_ticks <= idle_ticks + 1'd1;

    if (no_hsync && spare_known) begin
        spare_count <= spare_count + 1'd1;
        if (spare_count == 11'd13) spare_hs <= 0;
        if (spare_count == spare_period) begin
            spare_hs    <= 1;
            spare_count <= 0;
        end
    end else if (no_hsync && raw_rise) begin
        spare_hs    <= 1;
        spare_count <= 0;
    end

    if (VSYNC_I && !vs_q) begin
        no_hsync     <= absent;
        absent       <= 0;
        spare_period <= 0;
    end else begin
        if (&idle_ticks) begin
            absent <= 1;
            // VSYNC may have stopped too, so fall back at once if possible.
            if (spare_known) no_hsync <= 1;
        end
        if (raw_rise && !(no_hsync && spare_known))
            spare_period <= idle_ticks[10:0];
    end
end

//------------------------------------------------------------------------------
// Admission. After a pulse, ignore HSYNC until it has had 190 ticks to come
// down (the S&KOH demo produces pulses that come too often).
//------------------------------------------------------------------------------

localparam [8:0] MIN_LOW_TICKS = 9'd190;
localparam [8:0] WRAPPED_HIGH_BUDGET = 9'd60;
// A 64-us line may arrive one character early after R2 moves. The budget
// includes the low sample that retires the mask. 252 ticks are 63 four-tick
// characters. crtc_type34.v also requires R0 >= 62 for HSYNC_WRAP_REARM.
// Change both together and keep both checks, because a short R0 can alias to
// a nominal learned period.
localparam [8:0] WRAPPED_MIN_PERIOD = MIN_LOW_TICKS + WRAPPED_HIGH_BUDGET + 9'd2;

// The hint must hold from the clock before the raw rise to the fall. Watch it
// on every clock, because an R0 write or a new context can drop it between
// ticks.
wire wrap_hint = WRAPPED_HSYNC_REARM && !H_CONTEXT_CLEAR && !no_hsync;
always @(posedge CLK) begin
    hint_low <= wrap_hint && !HSYNC_I;
    if (!wrap_hint)               hint_held <= 0;
    else if (HSYNC_I && hint_low) hint_held <= 1;
end

// MODEL LIMIT [VID-WRAPPED-HSYNC]: one C3 wrap can last up to 31 characters,
// and the ASIC emits monitor C-HSYNC inside that long pulse (ACCC §14.5.3
// p.139). On a trained cadence, cap the high time charged to the mask, so
// that an early next line is admitted. When a monitor accepts the next pulse
// is not measured.
wire wrapped_pulse = hint_held && wrap_hint && line_period >= WRAPPED_MIN_PERIOD &&
                     pulse_ticks > 9'd64 && pulse_ticks <= 9'd124;

wire line_hs   = no_hsync ? spare_hs : HSYNC_I && !hs_masked;
wire line_rise = line_hs && !line_hs_q;
wire line_fall = !line_hs && line_hs_q;

always @(posedge CLK) if (CE_4) begin
    if (hs_masked) begin
        if (!(&pulse_ticks)) pulse_ticks <= pulse_ticks + 1'd1;
        if (!HSYNC_I && pulse_ticks >= MIN_LOW_TICKS) hs_masked <= 0;
    end else if (raw_fall) begin
        hs_masked   <= 1;
        pulse_ticks <= wrapped_pulse ? pulse_ticks - WRAPPED_HIGH_BUDGET : 9'd0;
    end else if (raw_rise || line_rise) begin
        pulse_ticks <= 9'd1;
    end else if (HSYNC_I && !(&pulse_ticks)) begin
        pulse_ticks <= pulse_ticks + 1'd1;
    end
end

// Tags for the RGB path, from complete pulses that came from the pin.
// EXTRA_BYTE is the measured width, not R3. Pulses of four and five
// characters differ by eight Pixel-M2 (ACCC §14.4 pp.134-135).
always @(posedge CLK) if (CE_4) begin
    line_hs_q <= line_hs;
    if (no_hsync)       line_real <= 0;
    else if (line_rise) line_real <= 1;

    if (line_rise && !no_hsync) START_GEN <= ~START_GEN;
    if (line_fall) begin
        END_GEN    <= ~END_GEN;
        EXTRA_BYTE <= line_real && !no_hsync && pulse_ticks == 9'd16;
    end
end

//------------------------------------------------------------------------------
// Line time. The position runs from 0 to line_period - 1. The first admitted
// rise in VSYNC anchors it. The two lines that follow the VSYNC give the
// period. Two lines cancel the half-line offset of fake interlace.
//------------------------------------------------------------------------------

wire origin_held;   // the retrace part keeps the origin through this VSYNC
wire resume;        // ... and takes back an anchor on this tick

wire       anchor   = line_rise && VSYNC_I && !rise_in_vs && !origin_held;
wire [8:0] pos_next = &line_pos ? line_pos : line_pos + 1'd1;
wire [8:0] held_next = held_pos + 1'd1;
wire [8:0] pos = resume                                ? held_next :
                 (anchor || pos_next >= line_period)   ? 9'd0 : pos_next;

wire       retrain   = line_rise && VSYNC_I && !origin_held;
wire       count_rise = line_rise && !VSYNC_I && trained != 2'd3;
wire [1:0] trained_now = resume ? 2'd3 : retrain ? 2'd0 : trained + {1'b0, count_rise};
wire [9:0] span_next = &span ? span : span + 1'd1;

always @(posedge CLK) if (CE_4) begin
    line_pos <= pos;
    trained  <= trained_now;
    span     <= resume ? 10'h3ff : retrain ? 10'd0 : span_next;
    if (count_rise && trained == 2'd1) line_period <= span_next[9:1];

    if (line_rise) begin
        rise_in_vs <= VSYNC_I;
        on_origin  <= pos == 0;
    end else if (line_fall) begin
        on_origin  <= 0;
    end
end

//------------------------------------------------------------------------------
// Retrace. MODEL LIMIT [VID-DT-HOLDOVER]: a stretched line pair keeps its
// horizontal phase through an early VSYNC. A raw pulse of one character
// followed by another inside the mask identifies it, and holds the origin for
// the rest of that VSYNC. The first pulse of the burst may already have
// anchored a new origin. That anchor stays on trial until its checkpoint, the
// first tick where the two origins differ at an output, while held_pos counts
// on from the old one. The window is provisional: it comes from pin replay
// compared with a settled picture.
//------------------------------------------------------------------------------

wire retrace_live = VSYNC_I && !no_hsync && !H_CONTEXT_CLEAR;
wire period_usable = line_period >= MIN_PERIOD;
wire early_vsync = vs_start && trained == 2'd3 && period_usable &&
                   (vs_line || vs_age <= MIN_FIELD);
wire watching = retrace_live && (retrace == WATCH || early_vsync);
wire on_trial = retrace_live && retrace == TRIAL;
wire burst    = retrace_live && (retrace == WATCH || retrace == TRIAL) &&
                raw_rise && hs_masked && burst_ticks == 3'd4;

// An anchor can go on trial only where the old origin has nothing left to do
// before the verdict: no pulse, wrap or pending change within nine ticks.
wire trial_safe = &span && line_pos >= NOMINAL_FALL &&
                  {1'b0, line_pos} + 10'd9 < {1'b0, line_period} &&
                  offset == 0 && next_offset == 0 && !early_live && !served;

assign origin_held = retrace_live && retrace == HELD;
assign resume      = burst && retrace == TRIAL;

always @(posedge CLK) begin
    if (CE_4) begin
        held_pos <= on_trial ? held_next : pos_next;

        if (!retrace_live)                          retrace <= IDLE;
        else if (burst)                             retrace <= HELD;
        else if (watching && line_rise)             retrace <= anchor && trial_safe ? TRIAL : IDLE;
        else if (watching)                          retrace <= WATCH;
        else if (on_trial && pos == CHECKPOINT)     retrace <= IDLE;

        if (!watching && !on_trial)                 burst_ticks <= 0;
        else if (raw_rise)                          burst_ticks <= 3'd1;
        else if (HSYNC_I && burst_ticks != 0 && !(&burst_ticks))
                                                    burst_ticks <= burst_ticks + 1'd1;
    end
    if (H_CONTEXT_CLEAR) retrace <= IDLE;
end

//------------------------------------------------------------------------------
// Phase. While every pulse stays within 8 ticks of the origin, two lines give
// their mean position, and HSYNC_O moves by it from the next origin on. The
// mean cancels a displacement that alternates from line to line.
//------------------------------------------------------------------------------

// Signed distance of this tick from the nearest origin.
wire signed [9:0] phase = pos > {1'b0, line_period[8:1]} ?
    $signed({1'b0, pos}) - $signed({1'b0, line_period}) : $signed({1'b0, pos});
// Interval since the previous rise, less one period. That is also the
// distance from the previous phase to this one.
wire        [9:0] interval = since_rise + 1'd1;
wire signed [10:0] drift = $signed({1'b0, interval}) - $signed({2'b0, line_period});
wire regular   = drift == 0;
wire near      = phase >= -10'sd8 && phase <= 10'sd8 && drift >= -11'sd16 && drift <= 11'sd16;
wire one_tick  = phase == 10'sd1 || phase == -10'sd1;

// The period has not changed since the anchor.
wire anchor_settled = pos == CHECKPOINT || !period_usable;
wire period_ok = period_usable && (anchor_new || line_period == anchor_period);
wire steady_source = period_ok && !no_hsync;
wire locked = steady_source && trained_now == 2'd3;

// MODEL LIMIT [VID-LEADING-EDGE-HOLD]: when a long pulse still ends on the
// reference grid, keep the picture in place through a stable one-tick shift of
// its leading edge. The raw pulse gets shorter but the shaped Gate Array sync
// stays in place. Falls up to the nominal end of the Full pulse follow the
// ordinary phase rule. The hold starts when a rise one tick off follows one at
// the origin.
wire edge_held = edge_hold && one_tick && regular;
wire edge_step = one_tick && drift == {phase[9], phase} && phase_ref && locked;

// MODEL LIMIT [VID-SHORT-HSYNC-MIDPOINT]: an early, stationary four-character
// pulse recovered in vertical blank gets the midpoint displacement of its
// C-HSYNC (ACCC §14.4 pp.134-135). Both shifted edges fit within the line.
wire midpoint_pair = midpoint_ref && pair_short && EXTRA_BYTE && regular &&
                     phase >= -10'sd6 && phase < 0 &&
                     (VBLANK || (next_midpoint && next_offset == phase[4:0]));

// Both apply from the next origin on. A line that the early window owns has no
// midpoint pulse.
wire [4:0] offset_now   = anchor ? 5'd0 : pos == 0 ? next_offset : offset;
wire       midpoint_now = anchor ? 1'b0 : pos != 0 ? midpoint :
                          next_midpoint && EXTRA_BYTE && !early_live && !H_CONTEXT_CLEAR;

always @(posedge CLK) begin
    if (CE_4) begin
        offset   <= offset_now;
        midpoint <= midpoint_now;

        if (line_rise)            since_rise <= 0;
        else if (!(&since_rise))  since_rise <= interval;

        if (line_rise)            edge_hold <= edge_step || edge_held;
        else if (line_fall) begin
            edge_hold <= edge_hold && pos > NOMINAL_FALL && pos == fall_pos;
            fall_pos  <= pos;
        end

        // A new anchor becomes the reference for the period at its checkpoint,
        // unless the retrace part has taken it back. A line too short to use
        // may not reach the checkpoint, and is recorded at once.
        if (anchor)                          anchor_new <= 1;
        else if (resume || anchor_settled)   anchor_new <= 0;
        if (anchor_new && anchor_settled)    anchor_period <= line_period;

        if (anchor) begin
            phase_ref    <= !no_hsync;
            midpoint_ref <= !no_hsync;
        end else if (!steady_source || resume || (line_rise && locked && !near)) begin
            phase_ref    <= 0;
        end

        if (line_rise && phase_ref && locked && near && !anchor) begin
            pair_open <= !pair_open;
            if (!pair_open) begin
                pair_short <= EXTRA_BYTE;
            end else begin
                // The mean of the two phases, when it is a whole tick.
                next_offset   <= drift[0] || edge_held ? 5'd0 : phase[4:0] - drift[5:1];
                next_midpoint <= !edge_held && midpoint_pair;
            end
        end else if (line_rise || !steady_source) begin
            pair_open     <= 0;
            next_offset   <= 0;
            next_midpoint <= 0;
        end
    end
    if (H_CONTEXT_CLEAR) begin
        midpoint_ref  <= 0;
        next_midpoint <= 0;
    end
end

//------------------------------------------------------------------------------
// Early window. Recovers the ordinary Full window when raw sync settles more
// than 8 ticks ahead of the origin. Three pulses at one position in the
// vertical blank, the first two complete and of ordinary width, tell a stable
// displacement from short lines, VSYNC transients and masked edges. The
// measured period and the vertical line clock do not change.
// HARDWARE VERIFIED [VID-EARLY-RELOCK]: the CPC shows Madness Demo with both
// name columns visible and no black gap through the middle of the picture.
// MODEL LIMIT [VID-EARLY-RELOCK]: how the window gets there, and how far a
// pulse may then move before it lets go, is a display policy (ACCC §16.6
// pp.174-176).
//------------------------------------------------------------------------------

wire ordinary_fall = line_fall && line_real && pulse_ticks >= 9'd16 && pulse_ticks <= 9'd24;
wire early_open    = locked && VBLANK && !VSYNC_I;
wire early_take    = early_open && line_rise && regular && early_count == 2'd2 && !HSYNC_O;
// The window accepts pulses within 8 ticks of its own origin, as the trained
// one does. early_rise is 8 ticks after that origin, so such a pulse rises 0
// to 16 ticks before it. One complete pulse of ordinary width anywhere else
// releases the window. An isolated short edge does not.
wire early_leave   = anchor || !steady_source || (ordinary_fall && early_far);

wire       early_live_now = early_take || (early_live && !early_leave);
wire [8:0] early_rise_now = early_take ? pos + 9'd8 : early_rise;

always @(posedge CLK) if (CE_4) begin
    early_live <= early_live_now;
    early_rise <= early_rise_now;

    if (line_rise)      early_far <= early_live && early_rise - pos > 9'd16;
    else if (line_fall) early_far <= 0;

    if (!early_open)    early_repeat <= 0;
    else if (line_rise) early_repeat <= regular && phase < -10'sd8;

    if (!early_open || (early_live && early_leave)) early_count <= 0;
    else if (line_fall) begin
        if (!early_repeat || !ordinary_fall) early_count <= 0;
        else if (early_count != 2'd2)        early_count <= early_count + 1'd1;
    end
end

//------------------------------------------------------------------------------
// HSYNC_O. A pulse in the ordinary place rises 8 ticks after the mean phase
// and falls by position. The early window can start one before the origin, and
// the midpoint rule two ticks ahead of its place. An anchor may restart the
// position inside such a pulse, so it ends by time, and "served" stops the
// ordinary place from sending a second one.
//------------------------------------------------------------------------------

wire [8:0] place      = CHECKPOINT   + {{4{offset_now[4]}}, offset_now};
wire [8:0] place_end  = NOMINAL_FALL + {{4{offset_now[4]}}, offset_now};
wire       start_early = early_live_now && pos == early_rise_now;
wire       start_line  = !early_live_now && !served &&
                         pos == (midpoint_now ? place - 9'd2 : place);
wire       start_timed = start_early || (start_line && midpoint_now);

always @(posedge CLK) if (CE_4) begin
    if (start_timed)          pulse_left <= PULSE_TICKS;
    else if (pulse_left != 0) pulse_left <= pulse_left - 1'd1;

    if (start_timed)          served <= 1;
    else if (pos == (midpoint_now ? place_end : place)) served <= 0;

    if (pulse_left == 5'd1 || pos == place_end) HSYNC_O <= 0;
    else if (start_early || start_line)         HSYNC_O <= 1;
end

//------------------------------------------------------------------------------
// SHIFT. A pulse that rose at the origin and lasted four or five characters
// moves the picture by a byte, until the next checkpoint.
//------------------------------------------------------------------------------

// MODEL LIMIT [VID-MASKED-BYTE-PHASE]: keep an established Full byte phase
// when an early split sync masks the real pulse at the trained line origin.
// Only the live Full path sees the recovered phase. The ordinary classifier
// keeps running, so it is valid after a context change.
wire recovery_live = BYTE_PHASE_RECOVERY && !H_CONTEXT_CLEAR && !no_hsync && !VSYNC_I;
wire shift_level   = byte_shift || (recovered_shift && recovery_live);
assign SHIFT = shift_level ^ byte_invert;

always @(posedge CLK) begin
    if (CE_4) begin
        if (line_fall && on_origin) begin
            if (pos > 9'd28)                    byte_invert <= 0;
            if (pos == 9'd15)                   byte_invert <= 1;
            if (pos >= 9'd15 && pos < 9'd23)    byte_shift  <= 1;
        end
        if (pos == 0) begin
            masked_primary <= trained == 2'd3 && period_usable && raw_rise && hs_masked &&
                              !on_origin && shift_level && !byte_invert;
        end else if (masked_primary && !HSYNC_I) begin
            masked_primary <= 0;
            if (pos == 9'd16 || pos == 9'd20)   recovered_shift <= 1;
        end
        if (pos == CHECKPOINT) begin
            byte_shift      <= 0;
            recovered_shift <= 0;
        end
    end
    if (!recovery_live) begin
        masked_primary  <= 0;
        recovered_shift <= 0;
    end
end

//------------------------------------------------------------------------------
// Vertical. VSYNC is sampled once a line at the checkpoint, whatever HSYNC_O
// does. A VSYNC is accepted when more than 260 lines have passed since the
// last one. VSYNC_O rises a line later, for two lines at most, and falls with
// the raw VSYNC.
//------------------------------------------------------------------------------

// MODEL LIMIT [VID-SHORT-VSYNC]: some programs produce pairs of VSYNC pulses
// that last exactly one line. The late one is accepted but ends before the
// output line, and the early one is rejected and would then advance the stale
// line count. After a rejected pulse of that shape, complete the accepted one
// on the line clock: from the next checkpoint to the one after, or to the next
// raw rise.
wire       short_live   = !H_CONTEXT_CLEAR && !no_hsync;
wire       short_out    = short_open && short_live;
wire       short_whole  = short_live && vs_end && vs_left == 0;
wire       short_accept = short_whole && vs_rejected && vs_age == 0;
wire       vs_accept    = !vs_line && vs_age > MIN_FIELD;
wire [1:0] vs_lines_now = vs_accept ? 2'd0 : &vs_lines ? vs_lines : vs_lines + 1'd1;

always @(posedge CLK) begin
    // A new context ends a completed line at once, not at the next tick.
    if (short_open && !short_live) VSYNC_O <= 0;

    if (CE_4) begin
        if (pos == CHECKPOINT)        line_gate <= 1;
        else if (pos == NOMINAL_FALL) line_gate <= 0;

        if (vs_start) begin
            // Use the period from before this VSYNC can retrain it.
            vs_left      <= trained == 2'd3 && period_usable ? line_period - 1'd1 : 9'h1ff;
            vs_rejecting <= 0;
            short_due    <= 0;
            short_open   <= 0;
        end else if (VSYNC_I && !(&vs_left)) begin
            vs_left      <= vs_left - 1'd1;
        end else if (vs_end) begin
            vs_rejected  <= short_whole && vs_rejecting;
            short_due    <= short_accept;
        end

        if (VSYNC_I ? short_out : !short_out) VSYNC_O <= 0;

        if (pos == CHECKPOINT) begin
            vs_line <= VSYNC_I;
            if (!(&vs_age)) vs_age <= vs_age + 1'd1;

            if (VSYNC_I) begin
                vs_lines <= vs_lines_now;
                if (!vs_line) vs_rejecting <= !vs_accept;
                if (vs_accept) begin
                    vs_age     <= 0;
                    short_done <= 0;
                end
                if (vs_lines_now == 2'd1) begin
                    if (!(short_done && short_live)) VSYNC_O <= 1;
                end else if (vs_lines_now != 2'd2)   VSYNC_O <= 0;
            end else if (short_live && (short_due || short_accept)) begin
                short_due  <= 0;
                short_open <= 1;
                short_done <= 1;
                VSYNC_O    <= 1;
            end else if (short_open) begin
                short_open <= 0;
                VSYNC_O    <= 0;
            end
        end
    end
    if (!short_live) begin
        vs_left <= 9'h1ff;
        {vs_rejecting, vs_rejected, short_due, short_open, short_done} <= 0;
    end
end

//------------------------------------------------------------------------------
// Blanking
//------------------------------------------------------------------------------

localparam [8:0] BEGIN_VBORDER = 4 * 8 - 2;
localparam [8:0] END_VBORDER   = 37 * 8 + 6;
localparam [8:0] BEGIN_HBORDER = 49;
localparam [8:0] END_HBORDER   = 241;

always @(posedge CLK) if (CE_4) begin
    if (!(&hborder)) hborder <= hborder + 1'd1;
    hsync_q <= HSYNC_O;
    if (HSYNC_O && !hsync_q) begin
        hborder <= 0;
        HBLANK  <= 1;
    end

    // Lines are counted on the line clock. The boundaries below use the
    // horizontal position of HSYNC_O.
    line_gate_q <= line_gate;
    if (line_gate && !line_gate_q) begin
        if (!(&vborder)) vborder <= vborder + 1'd1;
        vsync_q <= VSYNC_O;
        if (VSYNC_O && !vsync_q) begin
            vborder <= 0;
            VBLANK  <= 1;
        end
    end

    if (hborder == BEGIN_HBORDER) begin
        HBLANK <= 0;
        if (vborder == BEGIN_VBORDER) VBLANK <= 0;
    end
    if (hborder == END_HBORDER) begin
        HBLANK <= 1;
        if (vborder == END_VBORDER) VBLANK <= 1;
    end
end

endmodule
