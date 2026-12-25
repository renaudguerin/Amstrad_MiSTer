//============================================================================
//  Amstrad Plus ASIC (AMS40489) hardware sprite engine.
//
// Places the 16 hardware sprites over the screen, using the CRTC counter taps
// from asic_video. This module decides where a sprite pixel exists and which
// palette entry it selects. The final priority (border > sprite 0 > ... >
// sprite 15 > screen) is applied in asic_video.
//
// Sources:
// - [ARNOLD] Arnold V specification
// - [ARNOLD-REV] revised Arnold V specification
// - [KT] Kevin Thacker, "Extra CPC Plus Hardware Information"
// - [QUASAR] Quasar, "L'ASIC"
// MAME's amstrad_plus_update_video_sprites() was a cross-reference for
// magnification, priority and palette mapping. MAME clips sprites to the
// display window and draws whole lines; this module follows the written
// sources there.
//
// Coordinates ([KT]):
// - The vertical compare line is (LineCounter<<3) | (RasterCounter & 7), or
//   {LINE, ROW[2:0]} here. Vertical Displayed does not gate it. A sprite
//   covers compare lines Y to Y + (16<<ymag) - 1, modulo the counter range.
// - The horizontal position is a free-running 10-bit dot counter, cleared when
//   the CRTC character counter wraps (HWRAP). A sprite covers dots X to X +
//   (16<<xmag) - 1. The counter wraps after 64 characters, so sprites repeat
//   on a line with R0 > 64.
// - X is signed in an unusual range: raw 0..767 is positive and raw 768..1023
//   is -256..-1. A negative sprite that reaches X=0 starts part-way through
//   its source row. One wholly to the left stays hidden.
//
// Every sprite has its own pixel memory with its own read port, so all sixteen
// are looked up on every dot and nothing is fetched ahead. A dot lasts four
// clocks. Counting the PIXEN edge that starts it as edge 0:
//   edge 1  the ASIC page stores a CPU write
//   edge 2  each sprite registers its window and reads its source pixel
//   edge 3  the winning colour is registered
//   edge 4  the next PIXEN, where asic_video samples SPR_EN and SPR_RGB
// CPU strobes change only on PHI enables, which are PIXEN edges, so every
// page write lands on edge 1 and shows from the dot in which it lands.
//
// Behaviour choices:
// - An X write inside the window cuts the sprite at once, and it reappears at
//   the new X ([ARNOLD-REV §2.1]).
// - MODEL LIMIT [ASIC-SPRITE-ROW]: a Y or magnification write selects the
//   new source row from the current dot.
//   [ARNOLD-REV §2.1] says attribute writes do not disable the sprite, and the
//   demo Eerie Forest relies on it continuing on the same line.
// - A CPU access to a sprite's pixel data blanks that sprite only, for the
//   access plus a short tail ([ARNOLD-REV §2.1]). The length of the hole has
//   not been measured. Register writes never blank.
// - Sprite colour c uses palette entry 16+c ([ARNOLD §2.2]).
//============================================================================

module asic_sprites
#(
	// The display area starts one character after the counter seam. The
	// motherboard sets this to 16 so that sprite X=0 is the first displayed
	// dot. The sprite unit tests use the zero default.
	parameter [9:0] H_ORIGIN_DOTS = 10'd0
)
(
	input        CLOCK,
	input        PIXEN,      // 16 MHz dot enable, one clock in four
	input        CLKEN,      // 1 µs character-clock enable (boundary strobe)
	input        HWRAP,      // line seam from asic_video
	input        nRESET,

	// CRTC taps from asic_video. LINE is the character-line counter C4.
	input  [6:0] LINE,
	input  [4:0] ROW,

	// Live attributes from asic_regs: X[9:0] of sprite n at [n*10 +: 10],
	// Y[8:0] at [n*9 +: 9], magnification {xcode,ycode} at [n*4 +: 4].
	// SPR_X_MOVED pulses on the first clock of a new X for SPR_X_IDX.
	input [159:0] SPR_X,
	input [143:0] SPR_Y,
	input  [63:0] SPR_MAG,
	input         SPR_X_MOVED,
	input   [3:0] SPR_X_IDX,

	// Sprite colours 17..31 from the ASIC palette: colour c (1..15) at
	// [(c-1)*12 +: 12], in {G,R,B} order.
	input [179:0] SPR_PAL,

	// Pixel-data access from asic_regs, which blanks the sprite
	input        ACC_EN,
	input  [3:0] ACC_IDX,

	// Pixel writes from the CPU or a snapshot: {sprite, row, column}. A
	// snapshot loads while nRESET holds this module, so reset does not gate
	// them.
	input               spr_wr_en,
	input        [11:0] spr_wr_addr,
	input        [3:0]  spr_wr_data,

	// Sprite plane into asic_video, valid at the PIXEN edge that ends the dot.
	output              SPR_EN,
	output      [11:0]  SPR_RGB,    // {R,G,B} nibbles
	output      [3:0]   SPR_IDX,    // winning sprite, for tests
	output      [15:0]  SPR_WIN     // sprites covering this dot, for tests
);

// ROW feeds the compare formula through bits [2:0] only.
wire unused = &{ROW[4:3], 1'b0};

wire [9:0] vline = {LINE, ROW[2:0]};   // (LineCounter<<3)|(RasterCounter&7) [KT]

// Dot counter. It reloads at HWRAP so that it reaches zero H_ORIGIN_DOTS after
// the seam.
localparam [9:0] HP_SEAM = 10'd0 - H_ORIGIN_DOTS;
wire      seam = CLKEN && HWRAP;
reg [9:0] hp;
always @(posedge CLOCK) begin
	if (!nRESET)    hp <= HP_SEAM;
	else if (PIXEN) hp <= seam ? HP_SEAM : hp + 10'd1;
end
wire hp_zero = (hp == 10'd0);

// An X write hides its sprite for the rest of the dot. The CPU cannot move two
// sprites within one dot, so one flag serves them all.
reg  x_moved_q;
wire x_moved = SPR_X_MOVED || x_moved_q;
always @(posedge CLOCK) x_moved_q <= nRESET && x_moved && !PIXEN;

// Access blanking. The tail restarts on every access and its length is an
// assumption (see the header). Two CPU accesses are at least four dots apart,
// so a tail is over before another sprite can start one.
reg [3:0] blank_idx;
reg [1:0] blank_dots;
always @(posedge CLOCK) begin
	if (!nRESET) blank_dots <= 2'd0;
	else if (ACC_EN) begin
		blank_idx  <= ACC_IDX;
		blank_dots <= 2'd2;
	end
	else if (PIXEN && blank_dots != 2'd0) blank_dots <= blank_dots - 2'd1;
end
wire blank = (blank_dots != 2'd0);

// Magnification codes 1, 2 and 3 are x1, x2 and x4. Code 0 disables the sprite
// but keeps the x4 window, which matters if it is enabled inside that window.
function [6:0] window_size;
	input [1:0] mag_code;
	case (mag_code)
		2'd1:    window_size = 7'd16;
		2'd2:    window_size = 7'd32;
		default: window_size = 7'd64;
	endcase
endfunction

// Source row or column for an offset inside the window.
function [3:0] source_index;
	input [5:0] offset;
	input [1:0] mag_code;
	case (mag_code)
		2'd1:    source_index = offset[3:0];
		2'd2:    source_index = offset[4:1];
		default: source_index = offset[5:2];
	endcase
endfunction

wire [15:0] opaque;        // sprite has a visible pixel on this dot
wire [63:0] pixel;         // its colour, sprite n at [n*4 +: 4]

genvar n;
generate
	for (n = 0; n < 16; n = n + 1) begin : sprite
		wire [9:0] x  = SPR_X[n*10 +: 10];
		wire [8:0] y  = SPR_Y[n*9 +: 9];
		wire [1:0] xc = SPR_MAG[n*4+2 +: 2];
		wire [1:0] yc = SPR_MAG[n*4 +: 2];

		// Offsets from the top left corner. The eleventh bit of dx keeps a
		// negative X from matching the counter's own top quarter.
		wire [10:0] dx = {1'b0, hp} - {&x[9:8], x};
		wire  [9:0] dy = vline - {{2{y[8]}}, y[7:0]};

		// The window opens at X, or at dot zero for a negative X that reaches
		// it, and closes after its width or when X moves. A moved sprite waits
		// for the counter to meet the new X.
		reg  window;
		wire moved = x_moved && (SPR_X_IDX == n);
		wire opens = (hp_zero || dx == 11'd0) && (dx < {4'd0, window_size(xc)});
		wire stays = window && !moved && (dx[6:0] != window_size(xc));
		always @(posedge CLOCK) begin
			if (!nRESET)    window <= 1'b0;
			else if (PIXEN) window <= !seam && (opens || stays);
		end

		reg covers;
		always @(posedge CLOCK)
			covers <= nRESET && (opens || stays) && !moved &&
			          (xc != 2'd0) && (yc != 2'd0) &&
			          (dy < {3'd0, window_size(yc)});

		asic_sprite_pixels pixels (
			.clk(CLOCK),
			.we(spr_wr_en && spr_wr_addr[11:8] == n),
			.wa(spr_wr_addr[7:0]), .d(spr_wr_data),
			.ra({source_index(dy[5:0], yc), source_index(dx[5:0], xc)}),
			.q(pixel[n*4 +: 4])
		);

		// Colour zero is transparent.
		assign opaque[n] = covers && (pixel[n*4 +: 4] != 4'd0) &&
		                   !(blank && blank_idx == n);
		assign SPR_WIN[n] = covers;
	end
endgenerate

// The lowest-numbered opaque sprite wins ([ARNOLD §2.1]).
reg       win_en,  win_en_q;
reg [3:0] win_idx, win_idx_q;
reg [3:0] win_pix, win_pix_q;
integer i;
always @(*) begin
	win_en  = 1'b0;
	win_idx = 4'd0;
	win_pix = 4'd0;
	for (i = 15; i >= 0; i = i - 1) begin
		if (opaque[i]) begin
			win_en  = 1'b1;
			win_idx = i[3:0];
			win_pix = pixel[i*4 +: 4];
		end
	end
end
always @(posedge CLOCK) begin
	win_en_q  <= win_en;
	win_idx_q <= win_idx;
	win_pix_q <= win_pix;
end

// Palette word {G,R,B} -> output channel order {R,G,B}. The palette stays
// live, so a write shows on the dot in which it lands.
wire [191:0] palette = {SPR_PAL, 12'd0};
wire  [11:0] colour  = palette[win_pix_q*12 +: 12];
assign SPR_EN  = win_en_q;
assign SPR_IDX = win_idx_q;
assign SPR_RGB = {colour[7:4], colour[11:8], colour[3:0]};

endmodule

// One sprite's 16x16 pixels. The write copies the ASIC page. A read that meets
// a write to the same pixel does not matter, because the access blanks the
// sprite. The contents start at zero, like the page's own copy.
/* verilator lint_off DECLFILENAME */
module asic_sprite_pixels (
/* verilator lint_on DECLFILENAME */
	input            clk, we,
	input      [7:0] wa, ra,
	input      [3:0] d,
	output reg [3:0] q
);
	(* ramstyle = "M10K, no_rw_check" *) reg [3:0] mem [0:255];
	integer i;
	initial for (i = 0; i < 256; i = i + 1) mem[i] = 4'd0;
	always @(posedge clk) begin
		if (we) mem[wa] <= d;
		q <= mem[ra];
	end
endmodule
