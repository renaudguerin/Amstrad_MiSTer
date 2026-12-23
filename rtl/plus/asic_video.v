// 40489 integrated video. The CRTC owns the bus, counters, sync and
// display timing. The pixel path samples DE_PIXEL at the character edge.
// CLKEN is the character edge from asic_ga_timing. It coincides with
// PIXEN and recurs every 16 PIXEN dots outside reset.
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium" by
//  Longshot (CC BY-NC-ND).
//  Serge Querne (Longshot / Logon System), https://shaker.logonsystem.eu
//  CC BY-NC-ND 4.0. Section and page references use the French edition.

module asic_video #(
	parameter ASIC_40226 = 1'b0
)
(
	input            CLOCK,
	input            CLKEN,      // 1 µs character-clock enable
	input            nRESET,

	// CRTC register bus (type-3 port decode sits upstream of this module)
	input            ENABLE,
	input            nCS,
	input            R_nW,
	input            RS,
	input      [7:0] DI,
	output     [7:0] DO,

	// Raster timing outputs. DE follows the R8 display skew (ACCC §19.2, types
	// 0/3/4). MA is the current video pointer VMA. RA is the scanline address;
	// on types 3/4 C9 also counts the adjustment lines (ACCC §11.2.6).
	output           HSYNC,
	output           HSYNC_WRAP_REARM,
	output           VSYNC,
	output           DE,
	output           FIELD,
	output           FRAME_FIELD,
	output           PROGRESSIVE, // Current R8 excludes both interlace modes
	output    [13:0] MA,
	output     [4:0] RA,

	// Horizontal counter C0 for the interrupt, sprite and DMA logic
	output     [7:0] HCC,

	// Vertical counters: C4 (character row), C9 (line in the row, and the
	// adjustment line index on types 3/4, ACCC §11.2.6) and the
	// adjustment-active flag.
	output     [6:0] LINE,
	output     [4:0] ROW,
	output           ADJ,

	// Split screen and soft scroll registers (asic_regs)
	input      [7:0] SPLT,
	input     [13:0] SSA,
	input      [7:0] SSCR,

	// ---- Pixel path ----
	input               PIXEN,     // 16 MHz dot enable; 16 dots per character
	input      [15:0]   VIDEOD,    // VRAM word for the current MA address:
	                               // {odd byte (second half), even byte}
	input               MODE_UPDATE_EN, // registered GA pulse at pix_cnt=0 before PIXEN
	input      [1:0]    GAMODE,    // legacy GA screen mode (RMR VM bits)
	input      [4:0]    BORDER_I,  // border hardware colour number
	input      [79:0]   INKR_I,    // 16 x 5-bit ink hardware colours; entry
	                               // k occupies INKR_I[k*5 +: 5]
	output     [3:0]    RGB_R,     // 4-bit levels per channel ([KT]: 0/6/15)
	output     [3:0]    RGB_G,
	output     [3:0]    RGB_B,
	output     [4:0]    PEN,       // for tests:
	                               // {showing_border, decoded ink nibble}

	// Sprite plane. HWRAP marks the line seam for the sprite engine. SPR_* is
	// the selected sprite pixel. Priority is border > sprites > screen
	// ([ARNOLD §2.1]), and HSYNC blanks everything.
	output           HWRAP,
	input            SPR_EN,
	input     [11:0] SPR_RGB,

	// ---- 12-bit palette port ([ARNOLD §2.2]) ----
	//
	// PAL_ADDR names the entry for this dot (pens 0-15 inside DE, 16 for the
	// border) and PAL_RGB returns it as {G,R,B}. asic_regs registers the read.
	// The one-clock delay is hidden because PIXEN is active one clock in four.
	//
	// PAL_EN high selects this port; legacy PENR/INKR writes still reach the
	// screen because asic_regs copies them into entries 0-16. PAL_EN low
	// selects the internal colour table, for the 40226 variant and for unit
	// tests without asic_regs.
	input            PAL_EN,
	output     [4:0] PAL_ADDR,
	input     [11:0] PAL_RGB,

	// ---- Snapshot restore (CRTC registers and v3 counters) ----
	//
	// SNA_LOAD is the shared sna_apply pulse and every input is a settled
	// header value. This module is already out of reset when it arrives. SNA
	// v3 does not record the pointer latches, the field parity, pending
	// interlace events or the pixel shifter. The pointers restart from R12/R13
	// and the rest from reset values, so the first frame may differ.
	input            SNA_LOAD,
	input      [4:0] SNA_ADDR,   // header 42: selected register index
	// The header carries whole bytes while several CRTC registers are
	// narrower, and R10/R11 are read-only status groups with no storage on
	// type 3, so parts of this bus are deliberately never read.
	/* verilator lint_off UNUSEDSIGNAL */
	input    [143:0] SNA_REGS,   // header 43-54: R0..R17, Rn at [n*8 +: 8]
	/* verilator lint_on UNUSEDSIGNAL */
	input      [7:0] SNA_HCC,    // header A9: C0
	input      [6:0] SNA_LINE,   // header AB: C4
	input      [4:0] SNA_RASTER, // header AC: C9
	input      [4:0] SNA_VTA,    // header AD: adjustment line index
	input      [3:0] SNA_HSW,    // header AE: HSYNC width count
	input      [3:0] SNA_VSW,    // header AF: VSYNC width count
	input            SNA_VS,     // header B0 bit 0
	input            SNA_HS,     // header B0 bit 1
	input            SNA_ADJ,    // header B0 bit 7
	input      [1:0] SNA_MODE,   // header 40 bits 1:0, settled GA mode

	output     [4:0] SNAP_ADDR,
	output   [143:0] SNAP_REGS,
	output     [3:0] SNAP_HSC,
	output     [3:0] SNAP_VSC
);

wire de_pixel;

crtc_type34 #(.ASIC_40226(ASIC_40226)) crtc (
	.CLOCK(CLOCK), .CLKEN(CLKEN), .nRESET(nRESET),
	.ENABLE(ENABLE), .nCS(nCS), .R_nW(R_nW), .RS(RS), .DI(DI), .DO(DO),
	.HSYNC(HSYNC), .HSYNC_WRAP_REARM(HSYNC_WRAP_REARM), .VSYNC(VSYNC),
	.DE(DE), .DE_PIXEL(de_pixel), .HWRAP(HWRAP),
	.FIELD(FIELD), .FRAME_FIELD(FRAME_FIELD), .PROGRESSIVE(PROGRESSIVE),
	.MA(MA), .RA(RA), .HCC(HCC), .LINE(LINE), .ROW(ROW), .ADJ(ADJ),
	.SPLT(SPLT), .SSA(SSA), .SCROLL_Y(SSCR[6:4]),
	.SNA_LOAD(SNA_LOAD), .SNA_ADDR(SNA_ADDR), .SNA_REGS(SNA_REGS),
	.SNA_HCC(SNA_HCC), .SNA_LINE(SNA_LINE), .SNA_RASTER(SNA_RASTER),
	.SNA_VTA(SNA_VTA), .SNA_HSW(SNA_HSW), .SNA_VSW(SNA_VSW),
	.SNA_VS(SNA_VS), .SNA_HS(SNA_HS), .SNA_ADJ(SNA_ADJ),
	.SNAP_ADDR(SNAP_ADDR), .SNAP_REGS(SNAP_REGS),
	.SNAP_HSC(SNAP_HSC), .SNAP_VSC(SNAP_VSC)
);

generate
if (ASIC_40226) begin : type4
pixels_40226 pixels (
	.CLOCK(CLOCK), .CLKEN(CLKEN), .PIXEN(PIXEN), .nRESET(nRESET),
	.HSYNC(HSYNC), .HWRAP(HWRAP), .DE(DE),
	.SCROLL_X(SSCR[3:0]), .BORDER_EXT(SSCR[7]),
	.VIDEOD(VIDEOD), .MODE_UPDATE_EN(MODE_UPDATE_EN), .GAMODE(GAMODE),
	.BORDER_I(BORDER_I), .INKR_I(INKR_I),
	.SPR_EN(SPR_EN), .SPR_RGB(SPR_RGB),
	.PAL_EN(PAL_EN), .PAL_ADDR(PAL_ADDR), .PAL_RGB(PAL_RGB),
	.RGB_R(RGB_R), .RGB_G(RGB_G), .RGB_B(RGB_B), .PEN(PEN),
	.SNA_LOAD(SNA_LOAD), .SNA_HS(SNA_HS), .SNA_MODE(SNA_MODE)
);
end else begin : type3
pixels_40489 pixels (
	.CLOCK(CLOCK), .CLKEN(CLKEN), .PIXEN(PIXEN), .nRESET(nRESET),
	.HSYNC(HSYNC), .HWRAP(HWRAP), .DE_PIXEL(de_pixel),
	.SCROLL_X(SSCR[3:0]), .BORDER_EXT(SSCR[7]),
	.VIDEOD(VIDEOD), .MODE_UPDATE_EN(MODE_UPDATE_EN), .GAMODE(GAMODE),
	.BORDER_I(BORDER_I), .INKR_I(INKR_I),
	.SPR_EN(SPR_EN), .SPR_RGB(SPR_RGB),
	.PAL_EN(PAL_EN), .PAL_ADDR(PAL_ADDR), .PAL_RGB(PAL_RGB),
	.RGB_R(RGB_R), .RGB_G(RGB_G), .RGB_B(RGB_B), .PEN(PEN),
	.SNA_LOAD(SNA_LOAD), .SNA_HS(SNA_HS), .SNA_MODE(SNA_MODE)
);
end
endgenerate

endmodule
