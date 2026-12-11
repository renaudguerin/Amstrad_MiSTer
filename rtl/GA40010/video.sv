// ====================================================================
//
//  Amstrad CPC Gate Array
//  Based on 40010-simplified_V03.pdf by Gerald
//  Pixel alignment follows the Amstrad CPC CRTC Compendium v1.11,
//  Serge Querne (Longshot / Logon System), https://shaker.logonsystem.eu
//  licensed CC BY-NC-ND 4.0; attribution required in distributed credits.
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


// MODEL LIMIT: Behavioural serializer introduced in d2fceca.
// The decap-derived phase and shifter reference is upstream 489f340,
// including the single mode latch on the fall of shaped C-HSYNC.
// The LOAD-time colour selection below departs from that reference.
// The shaped fall still starts the blank validity transaction.
// Compare the accepted byte, LOAD and shaped sync against that reference
// before changing mode publication, shift ownership or colour selection.
// French ACCC v1.11 §§9.1, 9.3.4 pp47,56–67 defines the pixel rules.
// The outgoing byte can supply pixels across a mode change. Its saved cursor
// and the validity of the last colour lookup govern that handoff.
module video (
 input clk, cen_16, input [7:0] S, input DISPEN_BUF, PHI_N,
 input [1:0] MODE, input SHAPED_HSYNC, MODE_SYNC_EN,
 input [7:0] VIDEO, input [4:0] BORDER, input [4:0] INKR[16],
 input FORCE_BLANK, input MODEL_RESET, PHASE_P, PHASE_N,
 input VIDEO_VALID,
 // Snapshot restore (ga40010 SNA_LOAD): load the post-edge state below.
 input SNA_SEED, input [64:0] SNA_STATE, output [64:0] SNAP_STATE,
 output reg BLUE_OE_N, BLUE, GREEN_OE_N, GREEN, RED_OE_N, RED
);

// The sequencer runs through model reset and restore. Only the display
// tag is saved. The lookup uses u1005 before LOAD replaces it with u1008.
reg load = 0, u1005 = 0;
wire u1008 = load ? DISPEN_BUF : u1005;

assign SNAP_STATE[64] = u1005;
always @(posedge clk) begin
    if (cen_16) load <= S[5] ^ S[6];
    if (SNA_SEED) u1005 <= SNA_STATE[64];
    else if (cen_16) u1005 <= u1008;
end

// HARDWARE VERIFIED: the stock CPC 664 R3=6 one-hot probe shows
// D6 red, D4 blue, D2 green and D0 yellow for both PRE and IN.
// See private local/captures/shaker-40010-onehot-disk-20261129 and
// the original SHAKER BI 01E1/01E5 replay.
// MODEL LIMIT (B26): take the requested colour mode at a byte load
// inside shaped HSYNC. The photos leave the physical latch open.
// The falling-edge mode transaction still owns blank validity.
reg [1:0] colour_mode = 0, blank_mode = 0, pending_mode = 0;
reg mode_pending = 0;
wire accept = cen_16 && mode_pending && (PHASE_P || PHASE_N);
wire accept_negative = accept && !PHASE_P;

assign SNAP_STATE[23:17] = {mode_pending, pending_mode, blank_mode, colour_mode};
always @(posedge clk) begin
    if (MODEL_RESET) begin
        mode_pending <= 0;
        pending_mode <= 0;
        blank_mode <= 0;
        colour_mode <= 0;
    end else if (SNA_SEED) begin
        {mode_pending, pending_mode, blank_mode, colour_mode} <= SNA_STATE[23:17];
    end else begin
        // Capture on any master clock. A coincident accept consumes the
        // previous request and leaves this one queued for the next PHI.
        if (MODE_SYNC_EN) begin
            pending_mode <= MODE;
            mode_pending <= 1;
        end else if (accept) mode_pending <= 0;

        if (accept) blank_mode <= pending_mode;
        if (cen_16 && load && SHAPED_HSYNC) colour_mode <= MODE;
        else if (accept) colour_mode <= pending_mode;
    end
end

// Byte ownership. The same shift schedule drives ordinary dots and
// replay from the last positive PHI to a negative PHI mode change.
function automatic advance(input [1:0] m, input [3:0] a);
    case (m)
        0, 3: advance = a == 4;
        1:    advance = a == 2 || a == 4 || a == 6;
        2:    advance = a >= 1 && a <= 7;
    endcase
endfunction

function automatic [3:0] sat_add(input [3:0] c, input [3:0] n);
    reg [4:0] sum;
    begin
        sum = {1'b0, c} + {1'b0, n};
        sat_add = sum > 8 ? 4'd8 : sum[3:0];
    end
endfunction

function automatic [3:0] replay_steps(input [1:0] m, input [3:0] lo, hi);
    integer i;
    begin
        replay_steps = 0;
        for (i = 1; i <= 7; i = i + 1)
            if (i > lo && i <= hi && advance(m, i[3:0]))
                replay_steps = replay_steps + 1'b1;
    end
endfunction

reg [7:0] byte_reg = 0;
reg byte_valid = 0;
reg [3:0] cursor = 0, age = 0;
reg anchor_valid = 0, anchor_owns_byte = 0;
reg [3:0] anchor_cursor = 0, anchor_age = 0;

// LOAD is dot 8 of the outgoing byte, beyond the last shift.
wire [3:0] event_age = load ? 4'd8 : age + 4'd1;
wire shift = advance(colour_mode, event_age);
wire [3:0] normal_cursor = sat_add(cursor, {3'd0, shift});
wire [3:0] replay_cursor = sat_add(anchor_cursor, replay_steps(pending_mode, anchor_age, event_age));
wire loaded_pending_mode = colour_mode != blank_mode && colour_mode == pending_mode;
wire replay = accept_negative && anchor_owns_byte && !loaded_pending_mode;

assign SNAP_STATE[16:0] = {age, cursor, byte_valid, byte_reg};
assign SNAP_STATE[33:24] = {anchor_age, anchor_cursor, anchor_owns_byte, anchor_valid};
always @(posedge clk) begin
    if (MODEL_RESET) begin
        byte_reg <= 0;
        byte_valid <= 0;
        cursor <= 0;
        age <= 0;
        anchor_valid <= 0;
        anchor_owns_byte <= 0;
        anchor_cursor <= 0;
        anchor_age <= 0;
    end else if (SNA_SEED) begin
        {age, cursor, byte_valid, byte_reg} <= SNA_STATE[16:0];
        {anchor_age, anchor_cursor, anchor_owns_byte, anchor_valid} <= SNA_STATE[33:24];
    end else if (cen_16) begin
        if (load) begin
            byte_reg <= VIDEO;
            byte_valid <= VIDEO_VALID;
            age <= 0;
        end else age <= event_age;

        // Replay uses the old anchor and takes precedence even on LOAD.
        if (replay) cursor <= replay_cursor;
        else if (load) cursor <= 0;
        else cursor <= normal_cursor;

        // A simultaneous LOAD leaves a valid anchor for the outgoing
        // byte, but that anchor cannot replay the incoming byte.
        if (load) anchor_owns_byte <= 0;
        else if (PHASE_P) anchor_owns_byte <= byte_valid;
        if (PHASE_P) begin
            anchor_cursor <= normal_cursor;
            anchor_age <= event_age;
            anchor_valid <= byte_valid;
        end
    end
end

// French ACCC v1.11 §9.2.2 pp49-50: the GA40010 ink-change position is
// common to all modes. Mode2's byte stream starts one pixel-M2 earlier,
// so it takes the new palette on its second dot, not its first. Sample
// its two inks and border one cen_16 earlier than the colour lookup;
// delaying the serializer instead would move ordinary static pixels.
reg [4:0] mode2_ink0 = 0, mode2_ink1 = 0, mode2_border = 0;
reg [4:0] colour = 0;
wire mode_is_0 = colour_mode == 0;
wire mode_is_1 = colour_mode == 1;
wire mode_is_2 = colour_mode == 2;
wire [7:0] shift_reg = byte_reg << cursor;
wire [3:0] cidx = {shift_reg[1], shift_reg[5], shift_reg[3], shift_reg[7]};
wire [3:0] pen = mode_is_0 ? cidx : mode_is_2 ? {3'd0, cidx[0]} : {2'd0, cidx[1:0]};
wire [4:0] display_ink = mode_is_2 ? (pen[0] ? mode2_ink1 : mode2_ink0) : INKR[pen];
wire [4:0] display_border = mode_is_2 ? mode2_border : BORDER;
wire refresh = mode_is_2 || !event_age[0];

// Legacy waveform taps show the incoming display selection at LOAD.
wire keep = !shift && !load;
wire colour_keep = !refresh;
wire ink_sel = refresh && u1008;
wire border_sel = refresh && !u1008;

assign SNAP_STATE[53:34] = {mode2_border, mode2_ink1, mode2_ink0, colour};
always @(posedge clk) begin
    if (MODEL_RESET) begin
        mode2_ink0 <= 0;
        mode2_ink1 <= 0;
        mode2_border <= 0;
        colour <= 0;
    end else if (SNA_SEED) begin
        {mode2_border, mode2_ink1, mode2_ink0, colour} <= SNA_STATE[53:34];
    end else if (cen_16) begin
        mode2_ink0 <= INKR[0];
        mode2_ink1 <= INKR[1];
        mode2_border <= BORDER;
        if (refresh) colour <= u1005 ? display_ink : display_border;
    end
end

// Blank validity follows blank_mode even when LOAD selected colour_mode
// early. A positive PHI starts a new interval after this dot's lookup.
reg colour_in_phase = 0, permit = 0;
reg blank_stage1 = 1, blank_stage2 = 1;
wire blank_refresh = blank_mode == 2 || !event_age[0];
wire invalidate = accept_negative && anchor_valid && (blank_refresh ? byte_valid : colour_in_phase);
wire arrival = cen_16 && !permit && blank_refresh && byte_valid && !accept;

assign SNAP_STATE[57:54] = {blank_stage2, blank_stage1, permit, colour_in_phase};
always @(posedge clk) begin
    if (MODEL_RESET) begin
        colour_in_phase <= 0;
        permit <= 0;
        blank_stage1 <= 1;
        blank_stage2 <= 1;
    end else if (SNA_SEED) begin
        {blank_stage2, blank_stage1, permit, colour_in_phase} <= SNA_STATE[57:54];
    end else if (cen_16) begin
        if (PHASE_P) colour_in_phase <= 0;
        else if (blank_refresh) colour_in_phase <= byte_valid;

        if (invalidate) begin
            permit <= 0;
            blank_stage1 <= 1;
            blank_stage2 <= 1;
        end else begin
            if (arrival) permit <= 1;
            blank_stage1 <= FORCE_BLANK || !(permit || arrival);
            blank_stage2 <= blank_stage1;
        end
    end
end

// The DAC publishes the previous colour and second blank stage together.
assign SNAP_STATE[63:58] = {BLUE_OE_N, BLUE, GREEN_OE_N, GREEN, RED_OE_N, RED};
always @(posedge clk) begin
    if (MODEL_RESET) begin
        {BLUE_OE_N, BLUE, GREEN_OE_N, GREEN, RED_OE_N, RED} <= 0;
    end else if (SNA_SEED) begin
        {BLUE_OE_N, BLUE, GREEN_OE_N, GREEN, RED_OE_N, RED} <= SNA_STATE[63:58];
    end else if (cen_16) begin
        if (blank_stage2) begin
            {BLUE_OE_N, BLUE, GREEN_OE_N, GREEN, RED_OE_N, RED} <= 0;
        end else begin
            BLUE_OE_N  <= ~((colour[1] | colour[2]) & (colour[3] | colour[4]));
            BLUE       <= colour[0];
            GREEN_OE_N <= (colour[1] & colour[2]) | ~(|colour[4:1]);
            GREEN      <= (~colour[2] & colour[0]) | colour[1];
            RED_OE_N   <= ~(|colour[4:1]) | (colour[3] & colour[4]);
            RED        <= (colour[0] & ~colour[4]) | colour[3];
        end
    end
end
endmodule
