//============================================================================
//  Amstrad Plus ASIC (AMS40489) hardware sprite engine — P4.
//
//  Behavioural companion to asic_video: consumes the CRTC type-3 counter
//  taps and composites the sprite plane between the screen and the border
//  (asic-reference §5 priority: border > sprite 0 > ... > sprite 15 >
//  screen). The final precedence mux lives in asic_video; this module only
//  decides WHERE a sprite pixel exists and WHAT palette entry it selects.
//
//  Sources: published ASIC references §4/§5 ([ARNOLD §2.1],
//  [ARNOLD-REV], [KT], [QUASAR]); each rule cites its source below. MAME
//  amstrad_m.cpp amstrad_plus_update_video_sprites() was used as the
//  behavioural cross-reference for magnification/priority/palette-entry
//  mechanics (architecture §6); where MAME approximates (it clips sprites
//  to the DE window and renders whole lines at DE-fall), this module
//  follows the written sources instead.
//
//  Coordinate model ([KT], "Describing how various comparisons are
//  calculated"):
//   - Vertical compare line = (LineCounter<<3) | (RasterCounter & 7),
//     i.e. {LINE, ROW[2:0]} from the CRTC taps; NOT gated by Vertical
//     Displayed ([KT]: "This value is *not* dependant on Vertical
//     Displayed"). A sprite occupies compare lines [Y, Y + (16<<ymag))
//     on that modular scale (MAME's signed range check agrees).
//   - Horizontal position hp is a free-running 10-bit dot counter within
//     the line ({char,dot} on a 64-character grid), cleared when the CRTC
//     character counter wraps (HWRAP). A sprite occupies [X,
//     X + (16<<xmag)). The scale wraps at exactly 64 characters, so a line
//     longer than 64 chars (R0 > 64) passes the sprite window again —
//     [KT]: "If CRTC R0>64, then the sprites may repeat horizontally".
//     X uses Arnold's unusual signed range: raw 0..767 is non-negative and
//     raw 768..1023 represents -256..-1. A negative sprite overlapping X=0
//     begins part-way through its source row; one wholly to the left stays
//     hidden instead of aliasing near the counter's far end. Positive values
//     remain available through 767 for widened CRTC displays. The compositor
//     clips them behind the border under standard timing, and the 10-bit
//     counter still makes them repeat when R0 exceeds 64 characters [KT].
//
//  Staging architecture: each sprite has TWO row banks. The active bank
//  feeds emission; at every line seam the engine promotes the inactive
//  bank when its row tag matches the new source row (zero-latency swap),
//  else promotes-and-retags it for refill. While a line runs, a background
//  walker speculatively fills the inactive bank with the predicted next
//  source row (current row + 1 while the vertical window continues). While
//  vertically inactive it instead preserves an entry row: row0 for Y>=0,
//  or the partial source row visible at compare-line0 for negative Y. With
//  enough inactive service time this covers both ordinary Y entry and a
//  frame restart, without knowing frame height. Mismatches (Y/mag rewrite,
//  other counter jumps, first frame) fall back to refill; the walker scans active banks
//  before speculative banks, and late bytes remain transparent until
//  delivered. Emission is gated on bank validity, delivery bits AND live
//  row-tag equality. A live Y/mag rewrite retargets staging immediately;
//  mismatched bytes stay transparent only until the new row is delivered.
//
//  Bandwidth model (named assumption ⚠ ASIC-REF §5): real hardware reads
//  sprite RAM with an undocumented internal mechanism. This model stages
//  row bytes through one shared registered port in asic_regs, sustaining
//  roughly one byte per three master clocks when uncontended (about 21
//  grants per 16-dot character at the production 4:1 clock ratio). That
//  capacity is finite against a worst-case urgent demand of 32
//  bytes/character (sixteen fully overlapped x1 sprites) plus 2
//  bytes/character of speculative steady-state traffic; no urgent refill is
//  promised to complete within one character. CPU page traffic preempts
//  individual grants; a CPU pixel-data access blanks that sprite briefly
//  and rejects its in-flight response. Pixel writes also update matching
//  staged bytes through write-through; accesses do not invalidate whole
//  banks (the underlying RAM is never corrupted, reference §5). Sustained overload
//  beyond port capacity leaves late bytes transparent until the walker
//  delivers them; no vector pins beyond-capacity behaviour because no rule
//  documents it.
//
//  Named model choices (each pinned by a vector):
//   - An X rewrite mid-window cuts the sprite immediately and it reappears
//     under the new X ([ARNOLD-REV §2.1]: "changing X/Y mid-display cuts
//     the sprite and continues it at the new position").
//   - Y/magnification rewrites retarget the row banks within the line.
//     Revised Arnold section 2.1 says attribute writes do not disable it;
//     Eerie Forest's before-X multiplex requires same-line continuation.
//     Fetch latency remains the bounded service model above, not a claimed
//     measurement of the ASIC's undocumented internal fetch mechanism.
//   - CPU access blanking ([ARNOLD-REV §2.1]): while asic_regs reports a
//     pixel-data access to sprite n, sprite n alone is suppressed plus a
//     short registered tail; hole shape beyond that is unmeasured
//     (⚠ pending capture). Register writes never blank (§5).
//   - Sprite colour c maps to palette entry 16+c (reference §5/§6);
//     MAME's 0x2420+2c indexing agrees.
//============================================================================

module asic_sprites
#(
	// The locked-ASIC pixel path delays the display area by one character.
	// Production sets this to 16 so sprite X=0 remains the top-left display
	// coordinate; standalone leaf vectors use the abstract zero-origin default.
	parameter [9:0] H_ORIGIN_DOTS = 10'd0
)
(
	input        CLOCK,
	input        PIXEN,      // 16 MHz dot enable
	input        CLKEN,      // 1 µs character-clock enable (boundary strobe)
	input        HWRAP,      // asic_video terminal-opportunity line seam
	input        nRESET,

	// CRTC taps (asic_video). ROW[2:0] enters the [KT] compare formula;
	// LINE is the character-line counter C4.
	input  [6:0] LINE,
	input  [4:0] ROW,

	// Attribute view from asic_regs (live register file):
	// sprite n X[9:0] at [n*10 +: 10], Y[8:0] at [n*9 +: 9],
	// magnification nibble {xcode,ycode} at [n*4 +: 4].
	input [159:0] SPR_X,
	input [143:0] SPR_Y,
	input  [63:0] SPR_MAG,

	// Sprite colour entries 17..31 from the ASIC palette: colour c (1..15)
	// at [(c-1)*12 +: 12], word layout {G,R,B} (reference §6).
	input [179:0] SPR_PAL,

	// Pixel-data access indicator from asic_regs (blanking side effect).
	input        ACC_EN,
	input  [3:0] ACC_IDX,

	// CPU pixel write-through into staged buffers (Phase P10 CG-3 closure)
	input               spr_wr_en,
	input        [11:0] spr_wr_addr,
	input        [3:0]  spr_wr_data,

	// Row-fetch port into the sprite pixel RAM (asic_regs). Pipelined:
	// REQ held until ACK pulses one clock after a granted edge; the CPU
	// port preempts individual grants. ADDR = {sprite[3:0], row[3:0],
	// byte[2:0]} addressing the row-major 16x16 nibble image.
	output reg          FQ_REQ,
	output reg   [10:0] FQ_ADDR,
	input        [7:0]  FQ_DATA,    // {odd nibble, even nibble}
	input               FQ_ACK,

	// Composited plane into asic_video (combinational, stable per dot).
	output              SPR_EN,
	output      [11:0]  SPR_RGB,    // {R,G,B} nibbles
	output      [3:0]   SPR_IDX,    // winning sprite (observability)
	output      [15:0]  SPR_WIN     // per-dot window&line active mask
);

/* verilator lint_off WIDTH */

// ROW feeds the compare formula through bits [2:0] only.
wire unused = &{ROW[4:3], 1'b0};

//----------------------------------------------------------------------
// Per-sprite decoded attributes and vertical compare (combinational).
// Everything derives from the live attribute buses and the CRTC taps so
// rewrites are visible where the rules say they are.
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

integer i;
always @(*) begin
	for (i = 0; i < 16; i = i + 1) begin
		c_xa[i]   = SPR_X[i*10 +: 10];
		c_xneg[i] = &SPR_X[i*10+9 -: 2];
		c_xmag[i] = (~SPR_X[i*10 +: 10]) + 10'd1;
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
		c_srow[i] = c_diff[i][5:0] >> c_ysh[i];  // diff < hgt keeps [3:0]
	end
end

//----------------------------------------------------------------------
// Horizontal window state.
//
// hp counts dots continuously through the line and reloads at HWRAP so
// hp mod 1024 reaches zero H_ORIGIN_DOTS after the CRTC seam. It therefore
// remains the display-relative {char,dot} position on a 64-character scale. A
// window arms when hp equals the stored X (once per 1024-dot pass — the
// documented R0>64 repeat falls out), advances one dot per PIXEN, and
// retires after c_wid dots. An X rewrite while a window is open kills
// emission combinationally (xs_q shadow mismatch) and the next equality
// re-arms under the new X ("cuts the sprite", [ARNOLD-REV §2.1]).
//----------------------------------------------------------------------

reg  [9:0]   hp;
reg          hp_zero;
reg  [15:0]  sx_on;
reg  [111:0] sx_cnt;   // 7 bits per sprite: dots consumed (up to 64)
reg  [159:0] xs_q;      // X shadows (rewrite detection)
reg  [15:0]  xs_hit;   // positive start comparison of hp against xs_q

reg [3:0] blank_cnt [0:15];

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

// Select the source pixel before the window mux. Keeping
// magnification on the data arms removes that mux from the shifter input
// without changing the dot phase. Six-bit offsets retain the old c_t
// truncation; code zero keeps the same x4 decode while c_ena disables it.
function [3:0] source_pixel;
	input [5:0] offset;
	input [1:0] mag_code;
	begin
		case (mag_code)
			2'd1: source_pixel = offset[3:0];
			2'd2: source_pixel = offset[4:1];
			default: source_pixel = offset[5:2];
		endcase
	end
endfunction

always @(*) begin
	for (i = 0; i < 16; i = i + 1) begin
		c_xeq[i] = !c_xneg[i] && (hp == c_xa[i]);
		c_xleft[i] = hp_zero && c_xneg[i] &&
		               ({2'b00, c_xmag[i]} < {4'b0000, c_wid[i]});
		c_chg[i] = (xs_q[i*10 +: 10] != c_xa[i]);
		c_keep[i] = sx_on[i] && !c_chg[i] &&
		            ({1'b0, sx_cnt[i*7 +: 7]} != c_wid[i]);
		// Emission rejects any live X/shadow mismatch. On an emitted dot,
		// xs_hit therefore gives the same answer as the live comparison.
		// Window updates below still sample live X even during a mismatch.
		c_spix[i]= c_xleft[i] ? source_pixel(c_xmag[i][5:0], c_xc[i]) :
		             xs_hit[i] ? 4'd0 :
		             source_pixel(sx_cnt[i*7 +: 6], c_xc[i]);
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
// Access-blanking side effect ([ARNOLD-REV §2.1]): a pixel-data access to
// sprite n suppresses sprite n only; staged banks are invalidated in the
// fetch block below so the display re-reads the fresh image. Retriggerable
// tail counter; the exact hole shape is unmeasured (named assumption,
// module header). Register writes never assert ACC_EN (asic_regs decode).
//----------------------------------------------------------------------

always @(posedge CLOCK) begin
	if (!nRESET) begin
		for (i = 0; i < 16; i = i + 1) blank_cnt[i] <= 4'd0;
	end
	else begin
		for (i = 0; i < 16; i = i + 1) begin
			if (ACC_EN && (ACC_IDX == i[3:0]))
				blank_cnt[i] <= 4'd2;
			else if (PIXEN && blank_cnt[i] != 4'd0)
				blank_cnt[i] <= blank_cnt[i] - 4'd1;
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

// Live Y/magnification changes can select a different row before the next
// seam. Retarget with the same promote/refill rules used at a line boundary
// rather than hiding the sprite until that boundary. This also primes a
// previously disabled sprite. Suppress the live path at the seam itself:
// d1w handles the settled new LINE/ROW taps on the following clock.
// Revised Arnold V section 2.1 (revision 115989, archived 2025-01-02):
// coordinate writes cut and resume at the new location without disabling
// the sprite. s13 pins Eerie's before-X case with ample service time.
reg [15:0] c_retarget;
always @(*) begin
	for (i = 0; i < 16; i = i + 1)
		c_retarget[i] = !d1w && !(CLKEN && HWRAP) && c_lact[i] &&
		                  (!sval[{i[3:0], abit[i]}] ||
		                   (srowtag[{i[3:0], abit[i]}*4 +: 4] != c_srow[i]));
end

// While visible, predict the following source row. While inactive, stage
// entry row0 for nonnegative Y, or the partial row visible at compare-line0
// for negative Y ([ARNOLD §2.1] signed coordinates). This cache policy avoids
// needing advance notice of the CRTC frame restart. It assumes enough
// inactive service time; a frame shorter than the sprite's visible window
// or an arbitrary counter jump still uses urgent refill. No frame height
// or extra pixel visibility is inferred from the cache admission rule.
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
			c_predrow[i] = SPR_Y[i*9+8] ? (c_entrydiff[i][5:0] >> c_ysh[i]) : 4'd0;
		end
	end
end

// Live Y/magnification writes can change prediction eligibility without
// changing the current row tag (e.g. diff63 and diff1023 both select row15
// at y4). Revised Arnold §2.1 requires the sprite at its new location when
// reached. Maintain a missing or mistagged prediction independently: preserve current
// bytes and a matching prediction rather than repeatedly flushing it.
reg [15:0] c_repredict;
always @(*) begin
	for (i = 0; i < 16; i = i + 1)
		c_repredict[i] = !d1w && !(CLKEN && HWRAP) && !c_retarget[i] &&
		                 c_predok[i] && (!sval[{i[3:0], ~abit[i]}] ||
		                 (srowtag[{i[3:0], ~abit[i]}*4 +: 4] != c_predrow[i]));
end

// Walk FSM: walk[7] divides two 128-slot halves — ACTIVE banks
// (emission-critical misses) first, then INACTIVE banks (speculative
// next-row prefill). Each half holds sixteen 8-byte blocks, one per
// sprite; both halves wrap continuously.
reg  [7:0] walk;
reg        walk_act;
wire [3:0] wk_s    = walk[6:3];
wire       wk_spec = walk[7];   // 0: ACTIVE banks, 1: INACTIVE (spec)
wire [2:0] wk_byte = walk[2:0];
wire       wk_go   = walk_act &&
                     c_ena[wk_s] &&
                     (walk[7] ? (c_predok[wk_s] && sval[{wk_s[3:0], ~abit[wk_s]}]) : c_lact[wk_s]);
// Increment the four-bit sprite index and flip the bank half when sprite
// 15 wraps. The combined index advances modulo 32 in one cycle. A full fit
// of this split still took 15:40 (90f235a, dispatch 32947815127).
wire       wk_wrap  = &walk[6:3];
wire [3:0] wk_s_nxt = walk[6:3] + 4'd1;
wire       wk_bank = wk_spec ? ~abit[wk_s] : abit[wk_s];
wire [7:0] wk_word = {wk_s, wk_bank, wk_byte};
wire [3:0] wk_row  = wk_spec ? srowtag[{wk_s[3:0], ~abit[wk_s]}*4 +: 4]
                             : c_srow[wk_s];

// The walker IS the port server: a fresh candidate is issued straight
// into the request registers (no intermediate queue). The registered
// issue/grant/completion handshake stalls the walk while a grant is in
// flight and sustains roughly one byte every three master clocks when
// uncontended; urgent refill therefore remains capacity-limited.
reg  [7:0]  fq_tag;            // word of the request currently on the port
reg  [3:0]  fq_row;            // source row the request was issued for
reg         fq_acc;            // target sprite accessed during this request
wire        do_pop  = FQ_REQ && FQ_ACK;
// The payload is only ours if nothing made it stale since issue: a seam
// retag of the target bank (row mismatch, robust to ACKs delayed behind
// CPU-port preemption), or a pixel-data access to the word's own sprite
// while the request sat in flight. ACC_EN is a level for the complete Z80
// memory cycle: the launch assignment below captures a hit on the issue
// edge, the in-flight walker tail records later high cycles, and the
// completion predicate checks fq_acc_hit for a hit on the ACK edge itself.
// This keeps a level that falls before the registered response from allowing
// the queued pre-write byte to overwrite a write-through nibble.
wire        fq_stale = fq_acc ||
                       (srowtag[fq_tag[7:3]*4 +: 4] != fq_row);
wire        fq_acc_hit = ACC_EN && (ACC_IDX == fq_tag[7:4]);
// Only the inactive bank is retagged by prediction maintenance; a current
// row completion in the same clock remains usable.
wire        fq_repredict = c_repredict[fq_tag[7:4]] &&
                           (fq_tag[3] != abit[fq_tag[7:4]]);

// Only one read can be outstanding. The walker tests this candidate
// only with FQ_REQ low, so sdone alone identifies bytes to skip.
wire [7:0]  pb_word  = wk_word;
wire        pb_fresh = wk_go && !d1w && !c_retarget[wk_s] &&
                       !(wk_spec && c_repredict[wk_s]) &&
                       !sdone[pb_word];

// asic_regs raises ACC_EN for the same sprite on every CPU pixel write, so
// fq_acc_hit already rejects a fetch that meets one. fq_wr_hit states that
// exclusion locally: each sprite then needs only one staging write address.
// A rejected byte stays undelivered and the walker requests it again.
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
		fq_tag  <= 8'd0;
		fq_row  <= 4'd0;
		fq_acc  <= 1'b0;
	end
	else begin
		d1w <= CLKEN && HWRAP;
		d2w <= d1w;

		//------------------------------------------------------------
		// Row maintenance at a seam or live attribute retarget. At d1w,
		// LINE/ROW show the new line. Promote the inactive bank on match,
		// otherwise promote-and-retag it for refill. The outgoing active
		// bank becomes the speculation target for the predicted row.
		//------------------------------------------------------------
		for (i = 0; i < 16; i = i + 1) begin
			if (d1w || c_retarget[i]) begin
				if (!c_ena[i]) begin
					// Disabled sprite: no banks staged, nothing
					// promoted or speculated (sval stays clear so
					// re-enabling refills from scratch).
					sval [{i[3:0], abit[i]}]   <= 1'b0;
					sval [{i[3:0], ~abit[i]}]  <= 1'b0;
				end
				else if (!c_lact[i]) begin
					// Out-of-window row numbers cannot evict an entry row.
					// Preserve both banks unless the desired entry tag changes.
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
					// ZERO-MISS PROMOTE: speculation prefilled
					// the other bank with exactly this row.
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
					// KEEP: the running bank already shows this
					// row (row repeated across the seam); ready
					// the idle bank for speculating next row.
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
					// REFILL: neither bank holds this row —
					// promote-and-retag the other bank; the
					// outgoing bank becomes the speculation
					// target for the predicted next row.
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
				// Newly eligible prediction, current bank still valid. Do not
				// promote or invalidate it while preparing the other bank.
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
				walk     <= 6'd0;
			end
		end
		else if (!FQ_REQ) begin
			if (pb_fresh) begin
				FQ_ADDR <= {wk_s, wk_row, wk_byte};
				fq_tag  <= pb_word;
				fq_row  <= wk_row;
				fq_acc  <= ACC_EN && (ACC_IDX == pb_word[7:4]);
				FQ_REQ  <= 1'b1;
			end
			// A disabled sprite's current 8-byte block is skipped
			// in a single clock by advancing the {bank,sprite}
			// block number (sprite s occupies walks 8s..8s+7
			// active and 128+8s..128+8s+7 speculative; each half
			// is skipped afresh when the lap reaches it)
			// with wrap from sprite 15 into the opposite half
			// (review pass-2 finding 1: preserving walk[7] trapped
			// the walk inside one half whenever sprite 15 was
			// disabled, which is the common case); the half flip is
			// the decoded wk_wrap XOR, not a carried bit.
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
// Emission and priority (combinational, stable per dot).
//
// Byte/nibble split indexes the active bank; bank validity, delivery bits
// and the live row-tag equality keep unwritten or stale bytes transparent
// (staging/bandwidth notes above). Priority: lowest sprite index wins
// among opaque pixels (reference §5; MAME renders 15 first / 0 last,
// matching).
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
		            (blank_cnt[i] == 4'd0);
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

/* verilator lint_on WIDTH */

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
