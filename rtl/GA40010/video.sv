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


// The shifter and lookup controls follow the 40010 schematic. Mode
// acquisition follows the latch pair seen on the 36AA die photographs. The
// fall of the shaped sync is a separate event, used only by the blank
// validity model.
module video (
 input clk, cen_16, input [7:0] S, input DISPEN_BUF, PHI_N,
 input [1:0] MODE, input SHAPED_HSYNC, MODE_SYNC_EN,
 input [7:0] VIDEO, input [4:0] BORDER, input [4:0] INKR[16],
 input FORCE_BLANK, input MODEL_RESET, PHASE_P, PHASE_N,
 input VIDEO_VALID,
 input SNA_SEED, input [1:0] SNA_MODE,
 output reg BLUE_OE_N, BLUE, GREEN_OE_N, GREEN, RED_OE_N, RED
);

// HARDWARE VERIFIED [GA-MODE-LATCH]: the mode follows the requested bits
// while SHAPED_HSYNC is high and holds them when it falls. Latch U1003/U1004
// appears transparent while U818.QN is low (docs/ga40010.md). Track it on
// every master clock, so that pulses shorter than a dot count.
//
// MODEL LIMIT [GA-PEN-DELAY]: the die does not show propagation times.
// colour_mode reaches the shift and lookup enables one dot after the latch,
// and pen_mode reaches the pen masks one dot later, together with the enables
// decoded beside it. CRTC 0 and 2 require the old mode on the first exposed
// dot (ACCC §9.3.4.3 p.58). pen_mode aligns the FPGA pipeline and does not
// claim an extra storage cell on the die.
reg [1:0] mode_hold = 0, colour_mode = 0, pen_mode = 0;
wire [1:0] latch_mode = SHAPED_HSYNC ? MODE : mode_hold;
always @(posedge clk) begin
    if (MODEL_RESET) begin
        mode_hold <= 0;
        colour_mode <= 0;
        pen_mode <= 0;
    end else if (SNA_SEED) begin
        mode_hold <= SNA_MODE;
        colour_mode <= SNA_MODE;
        pen_mode <= SNA_MODE;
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

// The sequencer runs through a snapshot restore. Hold the display tag while
// the shifter and blank pipeline discard the byte from before the restore.
reg load = 0, u1005 = 0, u1007 = 0, u1013 = 0;
reg colour_keep = 0, ink_sel = 0, border_sel = 0, shift = 0, keep = 0;
wire u1008 = load && !SNA_SEED ? DISPEN_BUF : u1005;
wire u1017 = mode_is_2 | (u1007 & u1013) | (mode_is_1 & u1013);
wire next_load = S[5] ^ S[6];
wire refresh = u1013 | mode_is_2;

always @(posedge clk) begin
    if (cen_16) begin
        load <= next_load;
        u1007 <= ~PHI_N;
        u1005 <= u1008;
        u1013 <= load | ~u1013;
        colour_keep <= ~refresh;
        ink_sel <= refresh & u1008;
        border_sel <= refresh & ~u1008;
        shift <= u1017 & ~next_load;
        keep <= ~u1017;
    end
end

// A mode change cannot bring back a bit already shifted out.
reg [7:0] shift_reg = 0;
wire [7:0] shift_out = {shift_reg[6:0], 1'b0};
wire [7:0] shift_inp = ({8{shift}} & shift_out) |
                       ({8{load}}  & VIDEO) |
                       ({8{keep}}  & shift_reg);
always @(posedge clk) begin
    if (MODEL_RESET || SNA_SEED) shift_reg <= 0;
    else if (cen_16) shift_reg <= shift_inp;
end

// The ink-change position is common to all modes (ACCC §9.2.2 pp.49-50). The
// Mode 2 byte stream starts one Pixel-M2 earlier, so it takes the new palette
// on its second dot. Sample its inks and border one cen_16 before the colour
// lookup. Delaying the serializer instead would move ordinary static pixels.
reg [4:0] mode2_ink0 = 0, mode2_ink1 = 0, mode2_border = 0;
reg [4:0] colour = 0;
wire full_pen = pen_mode == 0;
wire mono_pen = pen_mode == 2;
wire [3:0] cidx = {shift_reg[1], shift_reg[5], shift_reg[3], shift_reg[7]};
// Colour multiplexer of the schematic: U1301 and the bank select use Mode 0,
// U1303 passes bit 1 outside Mode 2, and bit 0 always selects the ink.
wire [3:0] pen = {cidx[3:2] & {2{full_pen}}, cidx[1] & ~mono_pen, cidx[0]};
wire [4:0] display_ink = mono_pen ? (pen[0] ? mode2_ink1 : mode2_ink0) : INKR[pen];
wire [4:0] display_border = mono_pen ? mode2_border : BORDER;
always @(posedge clk) begin
    if (MODEL_RESET || SNA_SEED) begin
        mode2_ink0 <= 0;
        mode2_ink1 <= 0;
        mode2_border <= 0;
        colour <= 0;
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
reg [1:0] blank_mode = 0, pending_mode = 0;
reg mode_pending = 0;
// Both PHI enables already include cen_16 in ga40010.
wire accept = mode_pending && (PHASE_P || PHASE_N);

always @(posedge clk) begin
    if (MODEL_RESET) begin
        mode_pending <= 0;
        pending_mode <= 0;
        blank_mode <= 0;
    end else if (SNA_SEED) begin
        {mode_pending, pending_mode, blank_mode} <= {1'b0, SNA_MODE, SNA_MODE};
    end else begin
        // The latch owns the mode for both paths. MODE can already hold a
        // newer write on this clock, which the closed latch rejected. Capture
        // on any master clock. An accept on the same clock consumes the
        // previous request and leaves this one for the next PHI.
        if (MODE_SYNC_EN) begin
            pending_mode <= mode_hold;
            mode_pending <= 1;
        end else if (accept) mode_pending <= 0;

        if (accept) blank_mode <= pending_mode;
    end
end

reg byte_valid = 0;

always @(posedge clk) begin
    if (MODEL_RESET || SNA_SEED) byte_valid <= 0;
    else if (cen_16 && load) byte_valid <= VIDEO_VALID;
end

// The old byte is sampled on LOAD, on alternate dots and on every Mode 2 dot.
// u1013 is low on the odd dots after LOAD. The sequencer runs through a
// restore and keeps the saved phase.
wire blank_refresh = load || !u1013 || blank_mode == 2;
wire sample_valid = byte_valid && blank_refresh;
reg permit = 0;
reg blank_stage1 = 1, blank_stage2 = 1;

// A negative accept flushes both blank stages.
wire invalidate = PHASE_N && mode_pending && byte_valid;
wire next_permit = !invalidate && (permit || (sample_valid && !accept));
always @(posedge clk) begin
    if (MODEL_RESET || SNA_SEED) begin
        permit <= 0;
        blank_stage1 <= 1;
        blank_stage2 <= 1;
    end else if (cen_16) begin
        permit <= next_permit;
        blank_stage1 <= FORCE_BLANK || !next_permit;
        blank_stage2 <= invalidate || blank_stage1;
    end
end

// The DAC publishes the previous colour and second blank stage together.
always @(posedge clk) begin
    if (MODEL_RESET || SNA_SEED) begin
        {BLUE_OE_N, BLUE, GREEN_OE_N, GREEN, RED_OE_N, RED} <= 0;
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
