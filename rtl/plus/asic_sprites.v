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
// Row staging: each sprite has two row banks. The active bank feeds the
// display. At every line seam the engine swaps banks if the other bank already
// holds the new source row; otherwise it retags that bank and refills it.
// During the line, a background walker fills the inactive bank with the row
// expected next. While the sprite is vertically inactive, that is the row on
// which it will enter: row 0 for Y >= 0, or the row visible at compare line 0
// for a negative Y. This covers a frame restart without knowing the frame
// height. The walker serves active banks before inactive ones. A pixel is
// shown only if its bank is valid, its byte has been delivered and the row tag
// matches, so a late byte is transparent until it arrives.
//
// Bandwidth (assumption): how the ASIC reads sprite RAM is undocumented. This
// model reads through one shared port in asic_regs, about one byte per three
// clocks, or 21 bytes per character at 64 MHz. The worst case, sixteen
// overlapping x1 sprites, needs 32 bytes per character plus 2 for prefetch, so
// a refill may take more than one character. Any byte still missing is
// transparent until the walker delivers it. CPU page reads take priority over
// single grants.
//
// Behaviour choices:
// - An X write inside the window cuts the sprite at once, and it reappears at
//   the new X ([ARNOLD-REV §2.1]).
// - A Y or magnification write retargets the row banks within the line.
//   [ARNOLD-REV §2.1] says attribute writes do not disable the sprite, and the
//   demo Eerie Forest relies on it continuing on the same line.
// - A CPU access to a sprite's pixel data blanks that sprite only, for the
//   access plus a short tail ([ARNOLD-REV §2.1]). The length of the hole has
//   not been measured. The access also rejects a fetch in flight for that
//   sprite, and a write updates any staged copy of the pixel. Register writes
//   never blank.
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
	input        PIXEN,      // 16 MHz dot enable
	input        CLKEN,      // 1 µs character-clock enable (boundary strobe)
	input        HWRAP,      // line seam from asic_video
	input        nRESET,

	// CRTC taps from asic_video. LINE is the character-line counter C4.
	input  [6:0] LINE,
	input  [4:0] ROW,

	// Live attributes from asic_regs: X[9:0] of sprite n at [n*10 +: 10],
	// Y[8:0] at [n*9 +: 9], magnification {xcode,ycode} at [n*4 +: 4].
	input [159:0] SPR_X,
	input [143:0] SPR_Y,
	input  [63:0] SPR_MAG,

	// Sprite colours 17..31 from the ASIC palette: colour c (1..15) at
	// [(c-1)*12 +: 12], in {G,R,B} order.
	input [179:0] SPR_PAL,

	// Pixel-data access from asic_regs, which blanks the sprite
	input        ACC_EN,
	input  [3:0] ACC_IDX,

	// CPU pixel writes, copied into the staged rows
	input               spr_wr_en,
	input        [11:0] spr_wr_addr,
	input        [3:0]  spr_wr_data,

	// Row-fetch port into the sprite pixel RAM (asic_regs). REQ is held until
	// ACK pulses, one clock after a granted edge. A CPU read can delay a
	// grant. ADDR = {sprite[3:0], row[3:0], byte[2:0]} into the 16x16 nibble
	// image.
	output reg          FQ_REQ,
	output reg   [10:0] FQ_ADDR,
	input        [7:0]  FQ_DATA,    // {odd nibble, even nibble}
	input               FQ_ACK,

	// Sprite plane into asic_video (combinational, stable for the whole dot).
	output              SPR_EN,
	output      [11:0]  SPR_RGB,    // {R,G,B} nibbles
	output      [3:0]   SPR_IDX,    // winning sprite, for tests
	output      [15:0]  SPR_WIN     // per-dot window&line active mask
);

// ROW feeds the compare formula through bits [2:0] only.
wire unused = &{ROW[4:3], 1'b0};

//----------------------------------------------------------------------
// Decoded attributes and vertical compare for each sprite (combinational).
// Everything comes from the live attributes and CRTC taps, so a register write
// takes effect at once.
//----------------------------------------------------------------------

wire [9:0] vline = {LINE, ROW[2:0]};   // (LineCounter<<3)|(RasterCounter&7) [KT]

reg [9:0]  c_xa   [0:15];   // stored X, Arnold raw range 0..767/-256..-1
reg        c_xneg [0:15];   // raw 768..1023 encodes -256..-1
reg [8:0]  c_xmag [0:15];   // magnitude for a negative X
reg [1:0]  c_xc   [0:15];   // X mag code (00 off, 01 x1, 10 x2, 11 x4)
reg [1:0]  c_yc   [0:15];   // Y mag code
reg [6:0]  c_wid  [0:15];   // horizontal window width in dots
reg [9:0]  c_hgt  [0:15];   // vertical window height in compare lines
reg [2:0]  c_ysh  [0:15];   // ymag shift
reg [2:0]  c_xsh  [0:15];   // xmag shift
reg [9:0]  c_diff [0:15];   // vline - Y (10-bit modular)
reg [3:0]  c_srow [0:15];   // source row index within the image
reg [15:0] c_lact;          // line-active (vertical window) mask
reg [15:0] c_ena;           // sprite enabled (both mag codes nonzero)

// Source index for an offset inside the window, from the magnification code.
// Code zero decodes as x4, but c_ena disables that sprite.
function [3:0] source_index;
	input [5:0] offset;
	input [1:0] mag_code;
	begin
		case (mag_code)
			2'd1: source_index = offset[3:0];
			2'd2: source_index = offset[4:1];
			default: source_index = offset[5:2];
		endcase
	end
endfunction

integer i;
always @(*) begin
	for (i = 0; i < 16; i = i + 1) begin
		c_xa[i]   = SPR_X[i*10 +: 10];
		c_xneg[i] = &SPR_X[i*10+9 -: 2];
		c_xmag[i] = (~SPR_X[i*10 +: 9]) + 9'd1;
		c_xc[i]   = SPR_MAG[i*4+3 -: 2];
		c_yc[i]   = SPR_MAG[i*4+1 -: 2];
		c_xsh[i]  = (c_xc[i] == 2'd1) ? 3'd0 :
		            (c_xc[i] == 2'd2) ? 3'd1 : 3'd2;
		c_ysh[i]  = (c_yc[i] == 2'd1) ? 3'd0 :
		            (c_yc[i] == 2'd2) ? 3'd1 : 3'd2;
		c_wid[i]  = 7'd16 << c_xsh[i];
		c_hgt[i]  = 10'd16 << c_ysh[i];
		c_diff[i] = vline - {{2{SPR_Y[i*9+8]}}, SPR_Y[i*9 +: 8]};
		c_ena[i]  = (c_xc[i] != 2'd0) && (c_yc[i] != 2'd0);
		c_lact[i] = c_ena[i] && (c_diff[i] < c_hgt[i]);
		c_srow[i] = source_index(c_diff[i][5:0], c_yc[i]);
	end
end

//----------------------------------------------------------------------
// Horizontal window.
//
// hp counts dots through the line and reloads at HWRAP so that hp mod 1024 is
// zero H_ORIGIN_DOTS after the seam. A window opens when hp equals the stored
// X, advances one dot per PIXEN and closes after c_wid dots. If X is written
// while the window is open, the xs_q mismatch stops the display at once, and
// the next equality opens the window at the new X.
//----------------------------------------------------------------------

reg  [9:0]   hp;
reg          hp_zero;
reg  [15:0]  sx_on;
reg  [111:0] sx_cnt;   // 7 bits per sprite: dots consumed (up to 64)
reg  [159:0] xs_q;      // X shadows (rewrite detection)
reg  [15:0]  xs_hit;   // positive start comparison of hp against xs_q

reg [1:0] blank_cnt [0:15];

localparam [9:0] HP_SEAM = 10'd0 - H_ORIGIN_DOTS;
wire seam = CLKEN && HWRAP;
wire [9:0] hp_next = seam ? HP_SEAM : hp + 10'd1;

// Combinational window terms shared by emission, next-state and snapshots.
reg [15:0] c_xeq;       // hp hits stored X this dot
reg [15:0] c_xleft;     // negative X overlaps the visible left edge
reg [15:0] c_chg;       // X rewritten since the shadow was sampled
reg [15:0] c_keep;      // current window can advance
reg [15:0] c_wact;      // emission window open this dot
reg [3:0]  c_spix [0:15];// source pixel index after magnification
reg [15:0] n_on;        // next-state window enables
reg [111:0] n_cnt;

always @(*) begin
	for (i = 0; i < 16; i = i + 1) begin
		c_xeq[i] = !c_xneg[i] && (hp == c_xa[i]);
		c_xleft[i] = hp_zero && c_xneg[i] &&
		               ({2'b00, c_xmag[i]} < {4'b0000, c_wid[i]});
		c_chg[i] = (xs_q[i*10 +: 10] != c_xa[i]);
		c_keep[i] = sx_on[i] && !c_chg[i] &&
		            (sx_cnt[i*7 +: 7] != c_wid[i]);
		// A live X that differs from the shadow is never displayed, so on a
		// displayed dot xs_hit equals the live comparison. The window updates
		// below still sample the live X. Each term selects its source pixel
		// before the mux, which keeps the mux out of the shifter input.
		c_spix[i]= c_xleft[i] ? source_index(c_xmag[i][5:0], c_xc[i]) :
		             xs_hit[i] ? 4'd0 :
		             source_index(sx_cnt[i*7 +: 6], c_xc[i]);
		n_on[i]  = c_xleft[i] || c_xeq[i] || c_keep[i];
		if (c_xleft[i])
			n_cnt[i*7 +: 7] = {1'b0, c_xmag[i][5:0]} + 7'd1;
		else if (c_xeq[i])
			n_cnt[i*7 +: 7] = 7'd1;
		else if (c_keep[i])
			n_cnt[i*7 +: 7] = sx_cnt[i*7 +: 7] + 7'd1;
		else
			n_cnt[i*7 +: 7] = sx_cnt[i*7 +: 7];
	end
	c_wact = (c_xleft | xs_hit | c_keep) & ~c_chg;
end

always @(posedge CLOCK) begin
	if (!nRESET) begin
		hp     <= HP_SEAM;
		hp_zero <= (HP_SEAM == 10'd0);
		sx_on  <= 16'd0;
		sx_cnt <= 112'd0;
		xs_q   <= 160'd0;
		xs_hit <= {16{HP_SEAM == 10'd0}};
	end
	else if (PIXEN) begin
		hp <= hp_next;
		hp_zero <= (hp_next == 10'd0);
		xs_q <= SPR_X;
		for (i = 0; i < 16; i = i + 1)
			xs_hit[i] <= !c_xneg[i] && (hp_next == c_xa[i]);
		if (seam) begin          // seams close every window
			sx_on  <= 16'd0;
			sx_cnt <= 112'd0;
		end
		else begin
			sx_on <= n_on;
			sx_cnt<= n_cnt;
		end
	end
end

//----------------------------------------------------------------------
// Access blanking ([ARNOLD-REV §2.1]): a pixel-data access to sprite n hides
// sprite n only. The tail counter restarts on every access. Its length is an
// assumption (see the header). The staged banks stay valid, because CPU writes
// update them.
//----------------------------------------------------------------------

always @(posedge CLOCK) begin
	if (!nRESET) begin
		for (i = 0; i < 16; i = i + 1) blank_cnt[i] <= 2'd0;
	end
	else begin
		for (i = 0; i < 16; i = i + 1) begin
			if (ACC_EN && (ACC_IDX == i[3:0]))
				blank_cnt[i] <= 2'd2;
			else if (PIXEN && blank_cnt[i] != 2'd0)
				blank_cnt[i] <= blank_cnt[i] - 2'd1;
		end
	end
end

//----------------------------------------------------------------------
// Dual-banked row staging and the fetch machinery.
//
// Index conventions:
//   word w = {sprite[3:0], bank, byte[2:0]}  (8 bits) -> row_bank/sdone
//   meta m = {sprite[3:0], bank}             (5 bits) -> srowtag/sval
//----------------------------------------------------------------------

reg  [255:0] sdone;            // delivered (usable for emission)
reg  [127:0] srowtag;          // [meta*4 +: 4]: staged row per {sprite,bank}
reg  [31:0]  sval;             // [meta]: bank contents are tagged/meaningful
reg  [15:0]  abit;             // active (emitting) bank per sprite

reg         d1w;               // one clock after the seam (taps = new line)
reg         d2w;               // two clocks after (post-swap state visible)

// A Y or magnification write can select a different row before the next seam.
// Apply the line-boundary rules at once instead of hiding the sprite until the
// seam ([ARNOLD-REV §2.1], see the header). This also prepares a sprite that
// was disabled. At the seam itself this path is off, and d1w handles the
// settled LINE/ROW one clock later.
reg [15:0] c_retarget;
always @(*) begin
	for (i = 0; i < 16; i = i + 1)
		c_retarget[i] = !d1w && !(CLKEN && HWRAP) && c_lact[i] &&
		                  (!sval[{i[3:0], abit[i]}] ||
		                   (srowtag[{i[3:0], abit[i]}*4 +: 4] != c_srow[i]));
end

// While the sprite is visible, predict the next source row. While it is not,
// predict its entry row: row 0 for Y >= 0, or the row visible at compare line
// 0 for a negative Y. A frame shorter than the sprite's visible height, or a
// jump of the counters, falls back to a normal refill. The prediction only
// fills the cache; it never makes a pixel visible.
reg [15:0] c_predok;
reg [3:0] c_predrow [0:15];
reg [9:0] c_entrydiff [0:15];
always @(*) begin
	for (i = 0; i < 16; i = i + 1) begin
		c_entrydiff[i] = 10'd0 - {{2{SPR_Y[i*9+8]}}, SPR_Y[i*9 +: 8]};
		if (c_lact[i]) begin
			c_predok[i] = ((c_diff[i] + 10'd1) < c_hgt[i]);
			c_predrow[i] = c_srow[i] + 4'd1;
		end
		else begin
			c_predok[i] = c_ena[i] && (!SPR_Y[i*9+8] || (c_entrydiff[i] < c_hgt[i]));
			c_predrow[i] = SPR_Y[i*9+8] ? source_index(c_entrydiff[i][5:0], c_yc[i]) : 4'd0;
		end
	end
end

// A Y or magnification write can make a prediction valid without changing the
// current row tag. With y4 magnification, for example, differences of 63 and
// 1023 both select row 15. Refill a missing or wrong prediction on its own,
// and keep the current bytes and any prediction that already matches.
reg [15:0] c_repredict;
always @(*) begin
	for (i = 0; i < 16; i = i + 1)
		c_repredict[i] = !d1w && !(CLKEN && HWRAP) && !c_retarget[i] &&
		                 c_predok[i] && (!sval[{i[3:0], ~abit[i]}] ||
		                 (srowtag[{i[3:0], ~abit[i]}*4 +: 4] != c_predrow[i]));
end

// Fetch walker. walk[7] selects the half: active banks first, whose missing
// bytes are visible, then inactive banks. Each half holds sixteen 8-byte
// blocks, one per sprite, and the walk wraps through both.
reg  [7:0] walk;
reg        walk_act;
wire [3:0] wk_s    = walk[6:3];
wire       wk_spec = walk[7];   // 0: ACTIVE banks, 1: INACTIVE (spec)
wire [2:0] wk_byte = walk[2:0];
wire       wk_go   = walk_act &&
                     c_ena[wk_s] &&
                     (walk[7] ? (c_predok[wk_s] && sval[{wk_s[3:0], ~abit[wk_s]}]) : c_lact[wk_s]);
// Increment the four-bit sprite index and flip the bank half when sprite 15
// wraps. The split keeps the carry chain short.
wire       wk_wrap  = &walk[6:3];
wire [3:0] wk_s_nxt = walk[6:3] + 4'd1;
wire       wk_bank = wk_spec ? ~abit[wk_s] : abit[wk_s];
wire [7:0] wk_word = {wk_s, wk_bank, wk_byte};
wire [3:0] wk_row  = wk_spec ? srowtag[{wk_s[3:0], ~abit[wk_s]}*4 +: 4]
                             : c_srow[wk_s];

// The walker issues straight into the request registers, with no queue. It
// stalls while a request is outstanding, which gives about one byte every
// three clocks. FQ_ADDR holds the sprite, row and byte. Hold the destination
// bank alongside it because the active bank can change before ACK.
reg         fq_bank;
wire [7:0]  fq_tag = {FQ_ADDR[10:7], fq_bank, FQ_ADDR[2:0]};
wire [3:0]  fq_row = FQ_ADDR[6:3];
reg         fq_acc;            // target sprite accessed during this request
wire        do_pop  = FQ_REQ && FQ_ACK;
// A response is stale if its bank was retagged since the request, or if the
// CPU accessed the same sprite's pixels in the meantime. ACC_EN is high for
// the whole Z80 memory cycle. The launch below catches an access on the issue
// edge, the walker records one while the request waits, and fq_acc_hit catches
// one on the ACK edge. Otherwise an old byte could overwrite a pixel the CPU
// has just written.
wire        fq_stale = fq_acc ||
                       (srowtag[fq_tag[7:3]*4 +: 4] != fq_row);
wire        fq_acc_hit = ACC_EN && (ACC_IDX == fq_tag[7:4]);
// Retagging for a prediction affects only the inactive bank. A byte for the
// current row in the same clock is still good.
wire        fq_repredict = c_repredict[fq_tag[7:4]] &&
                           (fq_tag[3] != abit[fq_tag[7:4]]);

// Only one read can be outstanding. The walker tests this candidate only with
// FQ_REQ low, so sdone alone shows which bytes to skip.
wire [7:0]  pb_word  = wk_word;
wire        pb_fresh = wk_go && !d1w && !c_retarget[wk_s] &&
                       !(wk_spec && c_repredict[wk_s]) &&
                       !sdone[pb_word];

// asic_regs raises ACC_EN for the same sprite on every CPU pixel write, so
// fq_acc_hit already rejects a fetch that meets one. fq_wr_hit states that
// exclusion locally, so each sprite needs only one staging write address. The
// walker requests a rejected byte again.
wire        fq_wr_hit = spr_wr_en && (spr_wr_addr[11:8] == fq_tag[7:4]);
wire        fill = nRESET && do_pop && !d1w && !c_retarget[fq_tag[7:4]] &&
                   !fq_stale && !fq_acc_hit && !fq_wr_hit && !fq_repredict;

// Row bytes: two 8-byte banks per sprite, each split into nibble arrays
// because a CPU write replaces one pixel and a fetch replaces two. A CPU
// write reaches both banks when both hold its row. Contents are not reset;
// sdone hides every byte until a fetch has written it whole.
//
// The arrays are read asynchronously and may be read at the address being
// written (no_rw_check). Emission never uses such a read: the byte fetched
// on the previous clock comes from fill_data_q, and blank_cnt hides a sprite
// from the edge that stores a CPU pixel until after the write has settled.
wire [7:0]  row_byte [0:15];   // byte under the dot, from the active bank
reg         fill_q;
reg  [7:0]  fill_tag_q;
reg  [7:0]  fill_data_q;
always @(posedge CLOCK) begin
	fill_q      <= fill;
	fill_tag_q  <= fq_tag;
	fill_data_q <= FQ_DATA;
end

genvar gs, gb;
generate
	for (gs = 0; gs < 16; gs = gs + 1) begin : row_spr
		wire       pix   = nRESET && spr_wr_en && (spr_wr_addr[11:8] == gs);
		wire [2:0] waddr = pix ? spr_wr_addr[3:1] : fq_tag[2:0];
		wire [7:0] wdata = pix ? {2{spr_wr_data}} : FQ_DATA;
		wire [2:0] raddr = c_spix[gs][3:1];
		wire [7:0] rdata [0:1];
		for (gb = 0; gb < 2; gb = gb + 1) begin : row_bank
			wire fill_we = fill && (fq_tag[7:3] == 2*gs + gb);
			wire pix_we  = pix && sval[2*gs + gb] &&
			               (srowtag[(2*gs + gb)*4 +: 4] == spr_wr_addr[7:4]);
			asic_sprite_row_lane lo (
				.clk(CLOCK), .we(fill_we || (pix_we && !spr_wr_addr[0])),
				.wa(waddr), .d(wdata[3:0]), .ra(raddr), .q(rdata[gb][3:0])
			);
			asic_sprite_row_lane hi (
				.clk(CLOCK), .we(fill_we || (pix_we && spr_wr_addr[0])),
				.wa(waddr), .d(wdata[7:4]), .ra(raddr), .q(rdata[gb][7:4])
			);
		end
		assign row_byte[gs] = abit[gs] ? rdata[1] : rdata[0];
	end
endgenerate

always @(posedge CLOCK) begin
	if (!nRESET) begin
		sdone   <= 256'd0;
		srowtag <= 128'd0;
		sval    <= 32'd0;
		abit    <= 16'd0;
		d1w     <= 1'b0;
		d2w     <= 1'b0;
		walk    <= 8'd0;
		walk_act<= 1'b0;
		FQ_REQ  <= 1'b0;
		FQ_ADDR <= 11'd0;
		fq_bank <= 1'b0;
		fq_acc  <= 1'b0;
	end
	else begin
		d1w <= CLKEN && HWRAP;
		d2w <= d1w;

		//------------------------------------------------------------
		// Row maintenance at a seam (d1w, when LINE/ROW show the new line) or
		// after an attribute write. Swap banks if the inactive one holds the
		// new row; otherwise swap and retag it for refill. The bank that was
		// active then receives the predicted row.
		//------------------------------------------------------------
		for (i = 0; i < 16; i = i + 1) begin
			if (d1w || c_retarget[i]) begin
				if (!c_ena[i]) begin
					// Disabled sprite: nothing is staged. With sval clear,
					// enabling it again refills from the start.
					sval [{i[3:0], abit[i]}]   <= 1'b0;
					sval [{i[3:0], ~abit[i]}]  <= 1'b0;
				end
				else if (!c_lact[i]) begin
					// The row number means nothing outside the window. Keep
					// both banks unless the entry row changes.
					if (c_predok[i] && (!sval[{i[3:0], ~abit[i]}] ||
					    (srowtag[{i[3:0], ~abit[i]}*4 +: 4] != c_predrow[i]))) begin
						sdone[{i[3:0], ~abit[i]}*8 +: 8] <= 8'd0;
						srowtag[{i[3:0], ~abit[i]}*4 +: 4] <= c_predrow[i];
						sval [{i[3:0], ~abit[i]}] <= 1'b1;
					end
					else if (!c_predok[i]) sval[{i[3:0], ~abit[i]}] <= 1'b0;
				end
				else if (sval[{i[3:0], ~abit[i]}] &&
				         (srowtag[{i[3:0], ~abit[i]}*4 +: 4]
				          == c_srow[i])) begin
					// The other bank already holds this row: swap.
					abit[i] <= ~abit[i];
					if (c_predok[i]) begin
						sdone[{i[3:0], abit[i]}*8 +: 8] <= 8'd0;
						srowtag[{i[3:0], abit[i]}*4 +: 4]
							<= c_predrow[i];
						sval [{i[3:0], abit[i]}] <= 1'b1;
					end
					else begin
						sval [{i[3:0], abit[i]}] <= 1'b0;
					end
				end
				else if (sval[{i[3:0], abit[i]}] &&
				         (srowtag[{i[3:0], abit[i]}*4 +: 4]
				          == c_srow[i])) begin
					// The active bank already holds this row. Prepare the
					// other bank for the next one.
					if (c_predok[i]) begin
						sdone[{i[3:0], ~abit[i]}*8 +: 8] <= 8'd0;
						srowtag[{i[3:0], ~abit[i]}*4 +: 4]
							<= c_predrow[i];
						sval [{i[3:0], ~abit[i]}] <= 1'b1;
					end
					else begin
						sval [{i[3:0], ~abit[i]}] <= 1'b0;
					end
				end
				else begin
					// Neither bank holds this row. Swap and refill the new
					// active bank; the old one takes the predicted row.
					sdone[{i[3:0], ~abit[i]}*8 +: 8] <= 8'd0;
					srowtag[{i[3:0], ~abit[i]}*4 +: 4] <= c_srow[i];
					sval [{i[3:0], ~abit[i]}] <= 1'b1;
					abit[i] <= ~abit[i];
					if (c_predok[i]) begin
						sdone[{i[3:0], abit[i]}*8 +: 8] <= 8'd0;
						srowtag[{i[3:0], abit[i]}*4 +: 4]
							<= c_predrow[i];
						sval [{i[3:0], abit[i]}] <= 1'b1;
					end
					else begin
						sval [{i[3:0], abit[i]}] <= 1'b0;
					end
				end
			end
			else if (c_repredict[i]) begin
				// A prediction has become valid and the active bank is still
				// good. Prepare the other bank only.
				sdone[{i[3:0], ~abit[i]}*8 +: 8] <= 8'd0;
				srowtag[{i[3:0], ~abit[i]}*4 +: 4] <= c_predrow[i];
				sval [{i[3:0], ~abit[i]}] <= 1'b1;
			end
		end

		//------------------------------------------------------------
		// Every ACK releases the port. Discard a stale response without
		// marking its byte valid, so the walker can retry the new row.
		if (do_pop) begin
			FQ_REQ <= 1'b0;
			if (fill) sdone[fq_tag] <= 1'b1;
		end

		//------------------------------------------------------------
		// Stall until ACK, then resume at the next candidate. Restarting
		// each character would starve the speculative half of the walk.
		//------------------------------------------------------------
		if (!walk_act) begin
			if (d2w) begin
				walk_act <= 1'b1;
				walk     <= 8'd0;
			end
		end
		else if (!FQ_REQ) begin
			if (pb_fresh) begin
				FQ_ADDR <= {wk_s, wk_row, wk_byte};
				fq_bank <= wk_bank;
				fq_acc  <= ACC_EN && (ACC_IDX == pb_word[7:4]);
				FQ_REQ  <= 1'b1;
			end
			// Skip a disabled sprite's 8-byte block in one clock. Sprite s
			// occupies walk 8s..8s+7 in the active half and 128+8s..128+8s+7
			// in the inactive half. The wrap from sprite 15 must flip the half
			// (wk_wrap). Keeping walk[7] there would trap the walk in one half
			// whenever sprite 15 is disabled.
			if (!c_ena[wk_s])
				walk <= {walk[7] ^ wk_wrap, wk_s_nxt, 3'd0};
			else
				walk <= walk + 8'd1;
		end
		else if (fq_acc_hit) begin
			fq_acc <= 1'b1;
		end
	end
end

//----------------------------------------------------------------------
// Pixel output and priority (combinational, stable for the whole dot). Among
// opaque pixels the lowest sprite number wins ([ARNOLD §2.1]).
//----------------------------------------------------------------------

reg [15:0] c_opq;
reg [4:0]  c_meta [0:15];
reg [7:0]  c_wsel [0:15];
reg [7:0]  c_word [0:15];
reg [3:0]  c_nibv [0:15];

always @(*) begin
	for (i = 0; i < 16; i = i + 1) begin
		c_meta[i] = {i[3:0], abit[i]};
		c_wsel[i] = {i[3:0], abit[i], c_spix[i][3:1]};
		c_word[i] = (fill_q && (fill_tag_q == c_wsel[i])) ? fill_data_q : row_byte[i];
		c_nibv[i] = c_spix[i][0] ? c_word[i][7:4] : c_word[i][3:0];
		c_opq[i]  = c_wact[i] && c_lact[i] &&
		            sval[c_meta[i]] &&
		            (srowtag[c_meta[i]*4 +: 4] == c_srow[i]) &&
		            sdone[c_wsel[i]] &&
		            (c_nibv[i] != 4'd0) &&
		            (blank_cnt[i] == 2'd0);
	end
end

reg win_found;
reg [3:0] win_idx;
reg [3:0] win_nib;
always @(*) begin
	win_found = 1'b0;
	win_idx   = 4'd0;
	win_nib   = 4'd0;
	for (i = 15; i >= 0; i = i - 1) begin
		if (c_opq[i]) begin
			win_found = 1'b1;
			win_idx   = i[3:0];
			win_nib   = c_nibv[i];
		end
	end
end

// Palette word {G,R,B} -> output channel order {R,G,B}. Explicit case:
// nested bit-selects of part-selects are not portable 1364-2001.
reg [11:0] win_word;
always @(*) begin
	case (win_nib)
		4'd1:  win_word = SPR_PAL[11:0];
		4'd2:  win_word = SPR_PAL[23:12];
		4'd3:  win_word = SPR_PAL[35:24];
		4'd4:  win_word = SPR_PAL[47:36];
		4'd5:  win_word = SPR_PAL[59:48];
		4'd6:  win_word = SPR_PAL[71:60];
		4'd7:  win_word = SPR_PAL[83:72];
		4'd8:  win_word = SPR_PAL[95:84];
		4'd9:  win_word = SPR_PAL[107:96];
		4'd10: win_word = SPR_PAL[119:108];
		4'd11: win_word = SPR_PAL[131:120];
		4'd12: win_word = SPR_PAL[143:132];
		4'd13: win_word = SPR_PAL[155:144];
		4'd14: win_word = SPR_PAL[167:156];
		4'd15: win_word = SPR_PAL[179:168];
		default: win_word = 12'd0;
	endcase
end

assign SPR_EN  = win_found;
assign SPR_IDX = win_idx;
assign SPR_WIN = c_wact & c_lact;
assign SPR_RGB = {win_word[7:4], win_word[11:8], win_word[3:0]};

endmodule

// Keep the inferred array outside generate loops. The caller bypasses
// a just-filled byte and blanks CPU pixel writes during read collisions.
/* verilator lint_off DECLFILENAME */
module asic_sprite_row_lane (
/* verilator lint_on DECLFILENAME */
	input        clk, we,
	input  [2:0] wa, ra,
	input  [3:0] d,
	output [3:0] q
);
	(* ramstyle = "MLAB, no_rw_check" *) reg [3:0] mem [0:7];
	always @(posedge clk)
		if (we) mem[wa] <= d;
	assign q = mem[ra];
endmodule
