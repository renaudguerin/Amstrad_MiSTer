// 40226 pixel shifter, mode handoff and RGB output.
// CLKEN is the character edge from asic_ga_timing. It coincides with
// PIXEN and recurs every 16 PIXEN dots outside reset.
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//  Serge Querne (Longshot / Logon System), https://shaker.logonsystem.eu
//  CC BY-NC-ND 4.0. Section and page references use the French edition.
//
// Plus references cited below:
// - [ARNOLD] Arnold V specification
// - [KT] Kevin Thacker, "Extra CPC Plus Hardware Information",
//   cpctech.cpc-live.com/docs/cpcplus.html
// - Grimware Gate Array page,
//   grimware.org/doku.php/documentations/devices/gatearray

module pixels_40226 (
	input            CLOCK,
	input            CLKEN,      // 1 µs character-clock enable
	input            nRESET,
	input            HSYNC,
	input            HWRAP,
	input      [3:0] SCROLL_X,
	input            BORDER_EXT,
	input            DE,
	input               PIXEN,     // 16 MHz dot enable; 16 dots per character
	input      [15:0]   VIDEOD,    // VRAM word for the current MA address:
	                               // {odd byte (second half), even byte}
	input               MODE_UPDATE_EN, // registered GA pulse at pix_cnt=0 before PIXEN
	input      [1:0]    GAMODE,    // legacy GA screen mode (RMR VM bits)
	input      [4:0]    BORDER_I,  // border hardware colour number
	input      [79:0]   INKR_I,    // 16 x 5-bit ink hardware colours; entry
	                               // k occupies INKR_I[k*5 +: 5]
	output reg [3:0]    RGB_R,     // 4-bit levels per channel ([KT]: 0/6/15)
	output reg [3:0]    RGB_G,
	output reg [3:0]    RGB_B,
	output reg [4:0]    PEN,       // for tests:
	                               // {showing_border, decoded ink nibble}
	input            SPR_EN,
	input     [11:0] SPR_RGB,
	input            PAL_EN,
	output     [4:0] PAL_ADDR,
	input     [11:0] PAL_RGB,

	input            SNA_LOAD,
	input            SNA_HS,
	input      [1:0] SNA_MODE
);

//----------------------------------------------------------------------
// Pixel path
//
// VIDEOD carries one word per character. The even byte is displayed on dots
// 0-7 and the odd byte on dots 8-15. Pens from left to right in each byte
// (Grimware "Byte/Pixel structure"):
//   mode 0: 2 pixels of 4 dots, {b1,b5,b3,b7} {b0,b4,b2,b6}
//   mode 1: 4 pixels of 2 dots, {b3,b7} {b2,b6} {b1,b5} {b0,b4}
//   mode 2: 8 pixels of 1 dot,  b7 first
//   mode 3: 2 pixels of 4 dots, {b3,b7} {b2,b6}
// Outside DE the border colour is shown. RGB is black during the delayed
// HSYNC. Vertical blanking comes from asic_ga_timing and is applied by the
// motherboard.
//
//----------------------------------------------------------------------

reg  [3:0] pix_cnt;    // dot index within the character (0..15)
reg        de_hold;    // DE captured at the character edge (post-skew)

reg  [1:0] mode_q;     // GAMODE latched on the qualified GA event
reg  [3:0] mode_hsync_history;
reg  [1:0] requested_mode;
reg        mode_pending;
wire       short_mode_handoff = mode_hsync_history == 4'b0110 &&
                                pix_cnt == 4'd0 && mode_q != GAMODE;
wire       mode_start = mode_pending && PIXEN && pix_cnt == 4'd2;

always @(posedge CLOCK) begin
	if (!nRESET) pix_cnt <= 4'd0;
	else if (SNA_LOAD) pix_cnt <= 4'd0;   // capture always precedes dot 0
	else if (PIXEN) pix_cnt <= CLKEN ? 4'd0 : (pix_cnt + 4'd1);
end

always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) de_hold <= 1'b0;
	else if (PIXEN && CLKEN) de_hold <= DE;
end

// A short raw HSYNC is accepted one character after it falls. The
// two-character case arrives with the samples low/high/high/low. A later R3
// write cannot change a finished pulse.
always @(posedge CLOCK) begin
	if (!nRESET) mode_hsync_history <= 4'b0000;
	else if (SNA_LOAD) mode_hsync_history <= {4{SNA_HS}};
	else if (CLKEN) mode_hsync_history <= {mode_hsync_history[2:0], HSYNC};
end

// The Gate Array side accepts a mode change after an HSYNC of at least 2 us
// (ACCC FR v1.11 §§9.3.1-9.3.3 pp.52-53). MODE_UPDATE_EN is that decision, and
// raw HSYNC alone must not change the mode. For a two-character HSYNC the
// 40226 shows one more old dot before it changes decoder (§9.3.4.1 p.54,
// §9.3.4.5 pp.69-73). Other HSYNC widths and bus phases are unverified on the
// 40226.
always @(posedge CLOCK) begin
	if (!nRESET) begin
		mode_q <= 2'b00;
		requested_mode <= 2'b00;
		mode_pending <= 1'b0;
	end
	else if (SNA_LOAD) begin
		// Use the header value. GAMODE still holds the old mode on this edge.
		mode_q <= SNA_MODE;
		// V3 has no in-flight mode change.
		mode_pending <= 1'b0;
	end
	else if (MODE_UPDATE_EN) begin
		if (short_mode_handoff) begin
			requested_mode <= GAMODE;
			mode_pending <= 1'b1;
		end else begin
			mode_q <= GAMODE;
			mode_pending <= 1'b0;
		end
	end
	else if (mode_start) begin
		mode_q <= requested_mode;
		mode_pending <= 1'b0;
	end
end

wire [2:0] s = pix_cnt[2:0];
wire [1:0] serializer_mode = mode_start ? requested_mode : mode_q;

// MODEL LIMIT [ASIC-MIXED-BYTE]: the decoder changes on dot 2 while
// the old mode still clocks that step (ACCC FR v1.11 §9.3.4.5 pp.69-73).
// No 40226 was measured.
// The byte loads on the edge before its first dot: the even byte at CLKEN, the
// odd byte at the end of dot 7. Every other dot reads the taps after its step.
// Dot 0 steps only for the early 40226 Mode 2 dot, and that is decided there
// because the mode can still change after the load. Dot 4 steps at every rate.
wire advance = mode_q == 2'd2 || (s != 3'd0 &&
               ((mode_q == 2'd1 && !s[0]) || s == 3'd4));

reg [7:0] shift_q;
wire [7:0] taps = advance ? {shift_q[6:0], 1'b0} : shift_q;
always @(posedge CLOCK) begin
	// Discard fetches made before the restore.
	if (!nRESET || SNA_LOAD) shift_q <= 8'd0;
	else if (PIXEN) shift_q <= CLKEN ? VIDEOD[7:0] :
	                           pix_cnt == 4'd7 ? VIDEOD[15:8] : taps;
end

// Only the first pen bit can precede the byte capture, at the start of a 40226
// Mode 2 byte (ACCC FR v1.11 §9.1 pp.47-48). Sample the live bus.
wire early_msb = serializer_mode == 2'd2 && s == 3'd7;
wire [3:0] pen_nib = {serializer_mode == 2'd0 && taps[1],
                      serializer_mode == 2'd0 && taps[5],
                      serializer_mode != 2'd2 && taps[3],
                      early_msb ? (pix_cnt[3] ? VIDEOD[7] : VIDEOD[15]) : taps[7]};

// [KT] measured colour table: hardware colour number -> {R,G,B}, with a middle
// level of 6. It agrees with the ga40010 DAC equations.
function [11:0] legacy_colour(input [4:0] hw);
	begin
		case (hw)
			5'd00: legacy_colour = {4'd6,  4'd6,  4'd6 };
			5'd01: legacy_colour = {4'd6,  4'd6,  4'd6 };
			5'd02: legacy_colour = {4'd0,  4'd15, 4'd6 };
			5'd03: legacy_colour = {4'd15, 4'd15, 4'd6 };
			5'd04: legacy_colour = {4'd0,  4'd0,  4'd6 };
			5'd05: legacy_colour = {4'd15, 4'd0,  4'd6 };
			5'd06: legacy_colour = {4'd0,  4'd6,  4'd6 };
			5'd07: legacy_colour = {4'd15, 4'd6,  4'd6 };
			5'd08: legacy_colour = {4'd15, 4'd0,  4'd6 };
			5'd09: legacy_colour = {4'd15, 4'd15, 4'd6 };
			5'd10: legacy_colour = {4'd15, 4'd15, 4'd0 };
			5'd11: legacy_colour = {4'd15, 4'd15, 4'd15};
			5'd12: legacy_colour = {4'd15, 4'd0,  4'd0 };
			5'd13: legacy_colour = {4'd15, 4'd0,  4'd15};
			5'd14: legacy_colour = {4'd15, 4'd6,  4'd0 };
			5'd15: legacy_colour = {4'd15, 4'd6,  4'd15};
			5'd16: legacy_colour = {4'd0,  4'd0,  4'd6 };
			5'd17: legacy_colour = {4'd0,  4'd15, 4'd6 };
			5'd18: legacy_colour = {4'd0,  4'd15, 4'd0 };
			5'd19: legacy_colour = {4'd0,  4'd15, 4'd15};
			5'd20: legacy_colour = {4'd0,  4'd0,  4'd0 };
			5'd21: legacy_colour = {4'd0,  4'd0,  4'd15};
			5'd22: legacy_colour = {4'd0,  4'd6,  4'd0 };
			5'd23: legacy_colour = {4'd0,  4'd6,  4'd15};
			5'd24: legacy_colour = {4'd6,  4'd0,  4'd6 };
			5'd25: legacy_colour = {4'd6,  4'd15, 4'd6 };
			5'd26: legacy_colour = {4'd6,  4'd15, 4'd0 };
			5'd27: legacy_colour = {4'd6,  4'd15, 4'd15};
			5'd28: legacy_colour = {4'd6,  4'd0,  4'd0 };
			5'd29: legacy_colour = {4'd6,  4'd0,  4'd15};
			5'd30: legacy_colour = {4'd6,  4'd6,  4'd0 };
			5'd31: legacy_colour = {4'd6,  4'd6,  4'd15};
			default: legacy_colour = 12'h000;
		endcase
	end
endfunction

// Horizontal soft scroll delay line (SCROLL_X) and border mask (BORDER_EXT).
reg [3:0] pen_delay [0:14];
integer p_idx;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		for (p_idx = 0; p_idx < 15; p_idx = p_idx + 1)
			pen_delay[p_idx] <= 4'd0;
	end
	else if (SNA_LOAD) begin
		// MODEL LIMIT [ASIC-SNA-SCROLL-LINE]: SNA v3 omits the delay line, so
		// with SCROLL_X != 0 up to 15 pixels after a restore show pen 0.
		for (p_idx = 0; p_idx < 15; p_idx = p_idx + 1)
			pen_delay[p_idx] <= 4'd0;
	end
	else if (PIXEN) begin
		pen_delay[0] <= pen_nib;
		for (p_idx = 1; p_idx < 15; p_idx = p_idx + 1)
			pen_delay[p_idx] <= pen_delay[p_idx - 1];
	end
end

wire [3:0] pen_delayed = (SCROLL_X == 4'd0) ? pen_nib : pen_delay[SCROLL_X - 4'd1];

// First displayed character of each line, for the BORDER_EXT border mask.
reg de_first_char;
always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) de_first_char <= 1'b0;
	else if (PIXEN && CLKEN) begin
		de_first_char <= DE && (!de_hold || HWRAP);
	end
end

// At the character edge the early Mode 2 dot of the 40226 belongs to the new
// byte, and to its display enable.
wire mode2_display_seam = mode_q == 2'b10 && CLKEN;
wire eff_de   = (mode2_display_seam ? DE : de_hold) & ~(BORDER_EXT & de_first_char);

// The 40226 shows a new colour from the second video byte, and Mode 2 shows
// that byte one dot earlier (ACCC FR v1.11 §9.2.2 pp.49-50). Sample the
// accepted Gate Array values at that boundary, including for the dot on the
// same edge.
wire [84:0] legacy_palette = {BORDER_I, INKR_I};
reg palette_restore;
wire ink_commit = palette_restore ||
                       (PIXEN && pix_cnt == (mode_q == 2'b10 ? 4'd7 : 4'd8));
reg [84:0] palette;
always @(posedge CLOCK) begin
	if (!nRESET) begin
		palette_restore <= 0;
		palette <= {5'd16, 80'd0};
	end else begin
		// The Gate Array restores its registers on the SNA_LOAD edge. Load the
		// settled palette before the first resumed dot.
		palette_restore <= SNA_LOAD;
		if (!SNA_LOAD && ink_commit) palette <= legacy_palette;
	end
end
wire [84:0] displayed_palette = !ink_commit ?
                                palette : legacy_palette;
wire [4:0] hw_sel = eff_de ? displayed_palette[pen_delayed*5 +: 5] :
                             displayed_palette[80 +: 5];

// Palette entry for this dot: the pen inside the display area, 16 (border)
// outside it ([ARNOLD §2.2]).
assign PAL_ADDR = eff_de ? {1'b0, pen_delayed} : 5'd16;

// asic_regs stores the word as {G,R,B}; this pipeline carries {R,G,B}.
wire [11:0] asic_rgb = {PAL_RGB[7:4], PAL_RGB[11:8], PAL_RGB[3:0]};

wire [11:0] rgb_mux = PAL_EN ? asic_rgb : legacy_colour(hw_sel);
// Delay only the RGB blank. Raw HSYNC and the mode and interrupt logic keep
// their own timing.
// Blank starts at Mode 2 pixel 19 (ACCC FR v1.11 §14.7.2
// p.144).
localparam HORIZONTAL_BLANK_DOTS = 17;
reg [HORIZONTAL_BLANK_DOTS-1:0] horizontal_blank_history;
always @(posedge CLOCK) begin
    if (!nRESET) horizontal_blank_history <= {HORIZONTAL_BLANK_DOTS{1'b0}};
    // The pixel history is not in the format. Fill it with the restored HSYNC
    // level, because HSYNC itself changes on this edge and an older value
    // would show colour during a restored HSYNC.
    else if (SNA_LOAD) horizontal_blank_history <= {HORIZONTAL_BLANK_DOTS{SNA_HS}};
    else if (PIXEN) horizontal_blank_history <=
        {horizontal_blank_history[HORIZONTAL_BLANK_DOTS-2:0], HSYNC};
end
wire        blank = horizontal_blank_history[HORIZONTAL_BLANK_DOTS-1];

// Priority: HSYNC blank, then border, then sprites, then screen ([ARNOLD
// §2.1]). The border includes the first character when BORDER_EXT extends it
// ([ARNOLD §2.5]), so it covers sprites there too. SPR_RGB is {R,G,B}.
wire show_spr = eff_de & SPR_EN;

always @(posedge CLOCK) begin
	if (!nRESET || SNA_LOAD) begin
		RGB_R <= 4'h0;
		RGB_G <= 4'h0;
		RGB_B <= 4'h0;
		PEN   <= 5'd0;
	end
	else if (PIXEN) begin
		PEN   <= {~eff_de, pen_delayed};
		RGB_R <= blank    ? 4'h0 :
		         show_spr ? SPR_RGB[11:8] : rgb_mux[11:8];
		RGB_G <= blank    ? 4'h0 :
		         show_spr ? SPR_RGB[7:4]  : rgb_mux[7:4];
		RGB_B <= blank    ? 4'h0 :
		         show_spr ? SPR_RGB[3:0]  : rgb_mux[3:0];
	end
end

endmodule
