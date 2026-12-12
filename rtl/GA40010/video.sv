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


// The 40010 shifter and lookup controls follow upstream 6c2c39b.
// Colour acquisition follows the photographed 36AA latch pair. The
// shaped fall remains a separate event for the blank validity model.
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

// HARDWARE VERIFIED: the CPC 664 (40010 37AA) R3=6 one-hot probe shows
// D6 red, D4 blue, D2 green and D0 yellow for both PRE and IN.
// See private local/captures/shaker-40010-onehot-disk-20261129 and
// the original SHAKER BI 01E1/01E5 replay.
//
// U1003/4 appear transparent while U818.QN is low (SHAPED_HSYNC high).
// See the 36AA contact trace in docs/ga40010.md.
// Track on every master clock, including pulses shorter than a dot.
//
// MODEL LIMIT (B26): the die does not establish propagation time.
// colour_mode reaches the shift and lookup enables one dot after the
// latch. pen_mode reaches the pen masks one dot later still, with the
// enables it was decoded alongside. Upstream drives the masks directly.
// French ACCC v1.11 §9.3.4.3 p58 requires the old mode on the first
// exposed dot for CRTC0/2. On the 37AA, L36X 2 to 0 rejects using
// colour_mode for the masks. The 1 to 2 bands reject direct latch
// lookup but also pass with colour_mode. pen_mode aligns the FPGA
// pipeline. No additional storage cell is established on the die.
// See docs/ga40010.md for the unresolved L36C/M/B/D ink transients.
//
// At a save edge (S=03) all three stages hold the same mode. A pulse
// opens only after that edge and no mode write lands in the dot before.
reg [1:0] mode_hold = 0, colour_mode = 0, pen_mode = 0;
wire [1:0] latch_mode = SHAPED_HSYNC ? MODE : mode_hold;
always @(posedge clk) begin
    if (MODEL_RESET) begin
        mode_hold <= 0;
        colour_mode <= 0;
        pen_mode <= 0;
    end else if (SNA_SEED) begin
        mode_hold <= SNA_STATE[18:17];
        colour_mode <= SNA_STATE[18:17];
        pen_mode <= SNA_STATE[18:17];
    end else begin
        if (SHAPED_HSYNC) mode_hold <= MODE;
        if (cen_16) begin
            colour_mode <= latch_mode;
            pen_mode <= colour_mode;
        end
    end
end
wire mode_is_0 = colour_mode == 0;
wire mode_is_1 = colour_mode == 1;
wire mode_is_2 = colour_mode == 2;

// The sequencer runs through reset and restore. At CCLK_EN_N (S=03)
// u1007 and u1013 are both high before the edge, so the next shift and
// refresh are unconditional. Only the saved display tag is needed to
// reconstruct ink vs border. LOAD also takes the incoming tag at u1008.
reg load = 0, u1005 = 0, u1007 = 0, u1013 = 0;
reg colour_keep = 0, ink_sel = 0, border_sel = 0, shift = 0, keep = 0;
wire u1008 = load ? DISPEN_BUF : u1005;
wire display_tag = SNA_SEED ? SNA_STATE[64] : u1008;
wire u1017 = mode_is_2 | (u1007 & u1013) | (mode_is_1 & u1013);
wire next_load = S[5] ^ S[6];
wire refresh = u1013 | mode_is_2;

assign SNAP_STATE[64] = u1005;
always @(posedge clk) begin
    if (SNA_SEED || cen_16) u1005 <= display_tag;
    if (cen_16) begin
        load <= next_load;
        u1007 <= ~PHI_N;
        u1013 <= load | ~u1013;
        colour_keep <= ~refresh;
        ink_sel <= refresh & display_tag;
        border_sel <= refresh & ~display_tag;
        shift <= u1017 & ~next_load;
        keep <= ~u1017;
    end
end

// Destructive shifter. A mode change cannot rewind a consumed bit.
reg [7:0] shift_reg = 0;
wire [7:0] shift_out = {shift_reg[6:0], 1'b0};
wire [7:0] shift_inp = ({8{shift}} & shift_out) |
                       ({8{load}}  & VIDEO) |
                       ({8{keep}}  & shift_reg);
always @(posedge clk) begin
    if (MODEL_RESET) shift_reg <= 0;
    // Older images store the original byte and a four-bit cursor.
    else if (SNA_SEED) shift_reg <= SNA_STATE[7:0] << SNA_STATE[12:9];
    else if (cen_16) shift_reg <= shift_inp;
end

// French ACCC v1.11 §9.2.2 pp49-50: the GA40010 ink-change position is
// common to all modes. Mode2's byte stream starts one pixel-M2 earlier,
// so it takes the new palette on its second dot, not its first. Sample
// its two inks and border one cen_16 earlier than the colour lookup;
// delaying the serializer instead would move ordinary static pixels.
reg [4:0] mode2_ink0 = 0, mode2_ink1 = 0, mode2_border = 0;
reg [4:0] colour = 0;
wire full_pen = pen_mode == 0;
wire mono_pen = pen_mode == 2;
wire [3:0] cidx = {shift_reg[1], shift_reg[5], shift_reg[3], shift_reg[7]};
wire [3:0] pen = full_pen ? cidx : mono_pen ? {3'd0, cidx[0]} : {2'd0, cidx[1:0]};
wire [4:0] display_ink = mono_pen ? (pen[0] ? mode2_ink1 : mode2_ink0) : INKR[pen];
wire [4:0] display_border = mono_pen ? mode2_border : BORDER;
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
        colour <= ({5{colour_keep}} & colour) |
                  ({5{ink_sel}} & display_ink) |
                  ({5{border_sel}} & display_border);
    end
end

// Only the blank validity path consumes the falling-edge transaction.
// Age and validity describe the current byte for this path and snapshots.
reg [1:0] blank_mode = 0, pending_mode = 0;
reg mode_pending = 0;
// Both PHI enables already include cen_16 in ga40010.
wire accept = mode_pending && (PHASE_P || PHASE_N);

assign SNAP_STATE[23:17] = {mode_pending, pending_mode, blank_mode, colour_mode};
always @(posedge clk) begin
    if (MODEL_RESET) begin
        mode_pending <= 0;
        pending_mode <= 0;
        blank_mode <= 0;
    end else if (SNA_SEED) begin
        {mode_pending, pending_mode, blank_mode} <= SNA_STATE[23:19];
    end else begin
        // The latch owns the mode for both paths. MODE can already hold a
        // newer write on this clock, which the closed latch rejected.
        // Capture on any master clock. A coincident accept consumes the
        // previous request and leaves this one queued for the next PHI.
        if (MODE_SYNC_EN) begin
            pending_mode <= mode_hold;
            mode_pending <= 1;
        end else if (accept) mode_pending <= 0;

        if (accept) blank_mode <= pending_mode;
    end
end

reg byte_valid = 0;
reg [3:0] age = 0;

// Save the effective byte at cursor zero. Bits 33:24 stay reserved.
assign SNAP_STATE[16:0] = {age, 4'd0, byte_valid, shift_reg};
assign SNAP_STATE[33:24] = 10'd0;
always @(posedge clk) begin
    if (MODEL_RESET) begin
        byte_valid <= 0;
        age <= 0;
    end else if (SNA_SEED) begin
        age <= SNA_STATE[16:13];
        byte_valid <= SNA_STATE[8];
    end else if (cen_16) begin
        if (load) byte_valid <= VIDEO_VALID;
        age <= load ? 4'd0 : age + 4'd1;
    end
end

// The old byte is sampled on LOAD, on alternate dots and every Mode 2 dot.
// Keep the saved age parity even when it differs from the free-running shifter.
wire blank_refresh = load || age[0] || blank_mode == 2;
wire sample_valid = byte_valid && blank_refresh;
reg permit = 0;
reg blank_stage1 = 1, blank_stage2 = 1;

// At PHI- (03/3f/fc/c0) a valid byte has a refresh on this dot or
// the preceding one (01/1f/fe/e0). Neither is PHI+. A reset clears
// validity and a snapshot resumes after 03. Keep the phase history
// for snapshots only. A negative accept flushes both blank stages.
wire invalidate = PHASE_N && mode_pending && byte_valid;
wire next_permit = !invalidate && (permit || (sample_valid && !accept));
reg colour_in_phase = 0;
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

        permit <= next_permit;
        blank_stage1 <= FORCE_BLANK || !next_permit;
        blank_stage2 <= invalidate || blank_stage1;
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
