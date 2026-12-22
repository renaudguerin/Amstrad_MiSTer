//============================================================================
//  Amstrad Plus ASIC (AMS40489): Gate Array functions outside the video path.
//  Bus sequencer, CPU and memory strobes, sync shaping, interrupts and the
//  legacy Gate Array register file.
//
// In Plus mode this module replaces the ga40010 netlist. It reproduces the
// Z80/SDRAM timing contract behaviourally: the 16 MHz sequencer,
// CCLK/PHI/READY/RAS/CAS, the monitor sync shaper, the 52-line interrupt
// counter and the legacy registers (INKR/BORDER/RMR) that feed asic_video.
// Pixel generation lives in asic_video.v.
//
// The state machines follow the published Gate Array timing description in
// "40010 simplified" V03 by Gerald (as does rtl/GA40010/ga40010.sv); this is
// an independent synchronous expression, licensed like its source.
// sim/plus/asic_ga_timing_diff_test.cpp compares the bus, clock, ROM and mode
// paths with ga40010 cycle by cycle and checks the expected one-character sync
// offset. Register payload decoding has directed vectors because ga40010 does
// not export those registers.
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium"
//  by Longshot (CC BY-NC-ND 4.0).
//
// Plus references cited below:
// - [ARNOLD-REV] revised Arnold V specification
// - [KT] Kevin Thacker, "Extra CPC Plus Hardware Information"
//
// Deliberate differences from ga40010:
// - The Gate Array side sees HSYNC one character late. See "Monitor-side sync
//   shaping" below.
// - Snapshot restore also seeds the sync and interrupt phase from the v3
//   header.
// - Registers have defined reset values: border 5'b10000 and RMR 0 as in
//   ga40010, INKR and the ink select 0. The real power-up contents of INKR and
//   the ink select are undocumented, so 0 is an assumption.
// - ASIC_MODE_SYNC_EN qualifies graphic-mode changes separately. It applies
//   the 2 us minimum HSYNC to the delayed window (ACCC FR v1.11 §§9.3.1-9.3.3
//   pp.52-53).
// - There is no video buffer or RGB section, because asic_video owns pixels,
//   and hence no DISPEN input.
//   - No ``ifdef VERILATOR`` shadow domain: the *_sync variants this module
//     mirrors are already fully synchronous.
//============================================================================

module asic_ga_timing
(
	input        clk,
	input        cen_16,    // 16 MHz dot-clock enable (64 MHz / 4)
	input        fast,      // CPU won't WAIT speed hack (OSD no_wait)

	input        RESET_N,

	// ASIC lock state from plus_mmu. While locked, a 101xxxxx write is an
	// alias of MRER. Once unlocked it belongs to RMR2 only and must not change
	// the mode, the ROM enables or the interrupt counter.
	input        plus_unlocked,

	// Z80 bus (chip-side view, same signals ga40010 samples). D[5] is
	// genuinely undecoded, exactly as in the reference.
	/* verilator lint_off UNUSEDSIGNAL */
	input [15:14] A,
	input [7:0]  D,
	/* verilator lint_on UNUSEDSIGNAL */
	input        MREQ_N,
	input        M1_N,
	input        RD_N,
	input        IORQ_N,

	// CRTC type-3 raster inputs (asic_video outputs)
	input        HSYNC_I,
	input        VSYNC_I,

	// ---- Bus/clock contract (mirrors ga40010 outputs consumed by the
	// motherboard: T80pa enables/wait, VRAM fetch block, crt_filter CE) ----
	output       CCLK,
	output       CCLK_EN_P,
	output       CCLK_EN_N,
	output reg   PHI_N,
	output       PHI_EN_N,
	output       PHI_EN_P,
	output reg   RAS_N,
	output       CAS_N,
	output reg   CASAD_N,
	output       READY,
	output       CPU_N,
	output       MWE_N,
	output       E244_N,
	output       ROMEN_N,
	output       RAMRD_N,
	output       ROM,
	// Video-buffer latch windows: CCLK_EN_P (ring state e0) and CCLK_EN_N
	// (state 03) are exactly the twice-per-character VIDEO_BUF phases of the
	// reference; the motherboard samples the VRAM byte on each to assemble
	// the 16-bit VIDEOD word for asic_video.

	// ---- Programmable raster interrupt ([ARNOLD-REV §2.4]) ----
	input  [7:0] pri,        // &6800 storage (asic_regs)
	input  [8:0] crtc_line,  // {VC5..VC0, RC2..RC0} from asic_video
	input        crtc_adj,   // vertical-adjust active: PRI never fires
	input        intack,     // acknowledge cycle (M1 low with IORQ low)
	output       int_last_raster, // "last acknowledge was raster" (DCSR bit 7)

	// ---- Sync shaping / interrupts (mirrors ga40010 sync outputs) ----
	output       HSYNC_O,
	output       VSYNC_O,
	output       SYNC_N,
	output       INT_N,
	output       VBLANK,    // ga40010 HCNTLT28 analogue
	output       MODE_SYNC_EN, // classic netlist-reference hdelay event
	output reg   ASIC_MODE_SYNC_EN, // qualified Plus decoder-mode update
	output [1:0] MODE,

	// ---- Legacy GA register file, driving asic_video ----
	output [4:0]  BORDER_O,   // border hardware colour number
	output [79:0] INKR_O,     // 16 hardware colour numbers, entry k at
	                          // [k*5 +: 5] (asic_video INKR_I packing)
	output [1:0]  GAMODE_O,   // RMR VM bits, unsynchronised; decoder
	                          // consumes them on ASIC_MODE_SYNC_EN

	// ---- Accepted legacy palette writes (Arnold V §2.2, secondary port) ----
	// Each accepted INKR write maps its 5-bit colour into the palette entry
	// at the pointer. The palette owner needs the write event, not the stored
	// value, because a repeated identical write restores the entry. WR is
	// combinational with the acceptance and gated by reset. ADDR is 0..15 for
	// pens and 16 for the border. The ink select cannot change on the same
	// cycle, so ADDR is coherent.
	output        LEGACY_PAL_WR,
	output [4:0]  LEGACY_PAL_ADDR,
	output [4:0]  LEGACY_PAL_DATA,

	// ---- Snapshot restore ----
	//
	// SNA_LOAD is the sna_apply pulse and every input is a settled header
	// value. A restore does not raise LEGACY_PAL_WR, so a restored 12-bit
	// palette survives it.
	//
	// The sync and interrupt state takes both the serialised counters and the
	// restored sync levels, so the next clock cannot see an HSYNC or VSYNC
	// edge that the file did not contain.
	input         SNA_LOAD,
	input   [4:0] SNA_INKSEL,   // header 2E
	// Hardware colours occupy the low five bits of each palette byte, and only
	// the low nibble of the RMR byte is a Gate Array control field; the rest is
	// reserved in the format and deliberately unread here.
	/* verilator lint_off UNUSEDSIGNAL */
	input [135:0] SNA_PALETTE,  // header 2F-3F, pen k at [k*8 +: 5]
	input   [7:0] SNA_CONFIG,   // header 40 (RMR: ROM enables + mode)
	/* verilator lint_on UNUSEDSIGNAL */
	input   [1:0] SNA_VSDELAY,  // header B2, REMAINING delayed-HSYNC count
	input   [5:0] SNA_INTCNT,   // header B3, interrupt scanline counter 0..51
	input         SNA_INT,      // header B4 (already attributed to this owner)
	input         SNA_VS,       // header B0 bit 0, raw CRTC VSYNC level
	input         SNA_HS,       // header B0 bit 1, raw CRTC HSYNC level

	output [4:0]  SNAP_INKSEL,
	output        SNAP_HROMEN,
	output        SNAP_LROMEN,
	output [5:0]  SNAP_INTCNT,
	output [4:0]  SNAP_HCNT
);

	wire reset = ~RESET_N;

//----------------------------------------------------------------------
// Sequencer S: eight-phase ring advanced by cen_16. U204 restarts the
// ring from bit 1 on an interrupt-acknowledge-flavoured bus state and is
// simultaneously part of the normal counting term (S[6] & ~S[7]).
//----------------------------------------------------------------------

	// Start in phase with SDRAM. Machine reset must not restart the ring.
	reg [7:0] S = 8'h00;
	wire U204 = (reset & ~M1_N & ~IORQ_N & ~RD_N) | (S[6] & ~S[7]);

	always @(posedge clk) begin
		if (cen_16) begin
			S[0] <= ~S[7];
			S[1] <= S[0] | U204;
			S[2] <= S[1] | U204;
			S[3] <= S[2] | U204;
			S[4] <= S[3] | U204;
			S[5] <= S[4] | U204;
			S[6] <= S[5] | U204;
			S[7] <= S[6];
		end
	end

	// PHI/RAS decode, registered on the dot clock.
	always @(posedge clk) begin
		if (cen_16) begin
			PHI_N   <= (S[1] ^ S[3]) | (S[5] ^ S[7]);
			RAS_N   <= (S[6] | ~S[2]) & S[0];
			CASAD_N <= RAS_N;
		end
	end

	assign PHI_EN_N = cen_16 & (S == 8'hc0 || S == 8'h03 || S == 8'h3f || S == 8'hfc);
	assign PHI_EN_P = cen_16 & (S == 8'h00 || S == 8'h0f || S == 8'hff || S == 8'hf0);
	assign CCLK     = ~(S[2] | S[5]);
	assign CCLK_EN_P = cen_16 & (S == 8'he0);
	assign CCLK_EN_N = cen_16 & (S == 8'h03);
	assign CPU_N    = ~(S[1] & ~S[7]);
	assign MWE_N    = ~(RD_N & S[0] & S[5]);
	assign E244_N   = ~(~IORQ_N & S[2] & S[3]);

	// READY: set-dominant RS latch in the main clock domain (set wins when
	// both terms are active on the same edge), holding between events.
	wire ready_set = (S[3] & ~S[6]);
	wire ready_rst = CASAD_N;
	reg  ready_hold;
	reg  ready_q;
	always @(*) begin
		if (ready_set)      ready_q = 1'b1;
		else if (ready_rst) ready_q = 1'b0;
		else                ready_q = ready_hold;
	end
	always @(posedge clk) ready_hold <= ready_q;
	assign READY = ready_q;

//----------------------------------------------------------------------
// CAS generation. U708 masks refresh: between the end of the M1 cycle and
// the release of MREQ, an active MREQ does not generate an active CAS
// (the DRAM row is refreshed by the CRTC address bus in that window).
// U712 stretches CAS across the CPU cycle; S_d1/S_d2 blank CAS during
// the video transfer phases.
//----------------------------------------------------------------------

	reg U708; // 0 = MREQ masked
	reg M1_N_d, MREQ_N_d;
	always @(posedge clk) begin
		M1_N_d   <= M1_N;
		MREQ_N_d <= MREQ_N;
	end

	always @(posedge clk or negedge RESET_N) begin
		if (!RESET_N)                 U708 <= 1'b1;
		else if (~M1_N_d & M1_N)      U708 <= 1'b0;
		else if (~MREQ_N_d & MREQ_N)  U708 <= 1'b1;
	end

	reg S_d1, S_d2; // u706 / u709
	always @(posedge clk) begin
		if (cen_16) begin
			S_d1 <= (~S[4] & S[5]) | (~S[3] & S[1]) | (S[1] & S[7]);
			S_d2 <= S_d1;
		end
	end

	wire U710    = ~U708 | MREQ_N | ~S[4] | S[5];
	wire u712_s  = S_d1;
	wire u712_r  = ~(S[2] & U710);
	reg  u712_hold;
	reg  u712_q;
	// Reset-dominant latch (reset wins on simultaneity).
	always @(*) begin
		if (u712_r)         u712_q = 1'b0;
		else if (u712_s)    u712_q = 1'b1;
		else                u712_q = u712_hold;
	end
	always @(posedge clk) u712_hold <= u712_q;

	assign CAS_N = u712_q | S_d1 | S_d2;

//----------------------------------------------------------------------
// Legacy register file: port &7Fxx, latched in the sequencer's register
// window, or at once in no-wait mode. RMR bit 4 resets the interrupt. INKR and
// the ink select reset to 0 (an assumption, see the header).
//----------------------------------------------------------------------

	reg [4:0] inksel;
	reg [4:0] border;
	reg [79:0] inkr; // entry k at [k*5 +: 5]
	reg       hromen, lromen, mode1, mode0;

	wire reg_latch = (S[0] & S[7]) | (fast & ~E244_N);
	wire reg_sel   = reg_latch & ~IORQ_N & ~A[15] & A[14] & M1_N;
	wire ink_en    = reg_sel & ~D[7] & ~D[6];
	wire border_en = reg_sel & ~D[7] &  D[6] &  inksel[4];
	// Locked 101xxxxx aliases MRER; unlocked 101xxxxx is RMR2 only.
	wire ctrl_en   = reg_sel &  D[7] & ~D[6] & (~plus_unlocked | ~D[5]);
	wire inkr_en   = reg_sel & ~D[7] &  D[6] & ~inksel[4];

	wire irq_reset = ctrl_en & D[4];

	// The !reset guards keep reset dominant while leaving every write a
	// top-level if. The else-wrapped form trips an internal error in
	// older Verilator (5.020 V3Gate ICE).
	integer sna_i;
	always @(posedge clk) begin
		if (reset) border <= 5'b10000;
		else if (SNA_LOAD) border <= SNA_PALETTE[128 +: 5];
		else if (border_en) border <= D[4:0];

		if (reset) {hromen, lromen, mode1, mode0} <= 4'd0;
		else if (SNA_LOAD) {hromen, lromen, mode1, mode0} <= SNA_CONFIG[3:0];
		else if (ctrl_en) {hromen, lromen, mode1, mode0} <= D[3:0];

		if (reset) begin
			inksel <= 5'd0;
			inkr   <= 80'd0;
		end
		if (!reset && SNA_LOAD) begin
			inksel <= SNA_INKSEL;
			for (sna_i = 0; sna_i < 16; sna_i = sna_i + 1)
				inkr[sna_i*5 +: 5] <= SNA_PALETTE[sna_i*8 +: 5];
		end
		if (!reset && !SNA_LOAD && ink_en)  inksel <= D[4:0];
		if (!reset && !SNA_LOAD && inkr_en) inkr[inksel[3:0]*5 +: 5] <= D[4:0];
	end

	assign BORDER_O  = border;
	assign INKR_O    = inkr;
	assign GAMODE_O  = {mode1, mode0};
	assign MODE      = {mode1, mode0};

	assign LEGACY_PAL_WR   = ~reset & (inkr_en | border_en);
	assign LEGACY_PAL_ADDR = border_en ? 5'd16 : {1'b0, inksel[3:0]};
	assign LEGACY_PAL_DATA = D[4:0];

	// Lower/upper ROM mapping exactly as the classic Gate Array decodes it;
	// in Plus mode plus_mmu overlays cartridge windows on top of this.
	wire rom_map_rom = (~lromen & ~A[15] & ~A[14]) | (~hromen & A[15] & A[14]);
	assign ROM     = rom_map_rom;
	assign ROMEN_N = ~rom_map_rom | MREQ_N | RD_N;
	assign RAMRD_N =  rom_map_rom | MREQ_N | RD_N;

//----------------------------------------------------------------------
// Monitor-side sync shaping and the 52-line interrupt counter.
//
// HARDWARE VERIFIED [ASIC-HSYNC-DEFER]: the Gate Array side of CRTC 3/4 sees
// HSYNC 1 us (one character) after the CRTC does (ACCC FR v1.11 §9.3.1 p.52,
// §15.2.2 p.149, §16.2.2 p.166, §16.2.5 p.168).
// MODEL LIMIT [ASIC-HSYNC-DEFER]: the phase of interrupt delivery inside that
// character is inferred.
//
// asic_video exports the undelayed HSYNC on CCLK_EN_N. Sampling it on the same
// strobe gives pri_hs_d, the one HSYNC that drives hcnt, hdelay, intcnt and
// PRI. A raw HSYNC that ends at C0=0 (R2+R3l == R0+1) therefore ends at C0=1
// here and counts after the VSYNC reset.
//
// hcnt counts 26 falling edges of the delayed HSYNC and then parks at 5'h1E.
// VSYNC_O (monitor C-VSYNC) needs hcnt in 4..7. VBLANK is active while hcnt is
// outside 28..31. hdelay shapes the delayed HSYNC into HSYNC_O, which puts
// C-HSYNC at C0 = R2+3..R2+6 (§15.2.2 p.149) and in phase with C-VSYNC inside
// SYNC_N. intcnt counts the same falling edges and requests an interrupt on
// the 52nd, or on the VSYNC_O rise when bit 5 is set. RMR bit 4 or a raster
// acknowledge clears the request.
//
// The logic runs on clk. The HSYNC delay and the VSYNC edge detectors sample
// once per character (CCLK_EN_N).
//----------------------------------------------------------------------

	// CRTC outputs delayed by one character (exactly 64 clocks from
	// asic_video's registers). The SNA v3 format does not record this stage,
	// so a restore seeds pri_hs_d from the raw HSYNC in header B0. pri_valid
	// stays low until the first CCLK_EN_N refills the delayed terms, so
	// neither reset nor restore can create a falling edge or a PRI request.
	reg       pri_hs_d;
	reg [8:0] pri_line_d;
	reg       pri_adj_d;
	reg       pri_valid;
	always @(posedge clk) begin
		if (reset) begin
			pri_hs_d  <= 1'b0;
			pri_valid <= 1'b0;
		end
		else if (SNA_LOAD) begin
			pri_hs_d   <= SNA_HS;
			pri_valid  <= 1'b0;
		end
		else if (CCLK_EN_N) begin
			pri_hs_d   <= HSYNC_I;
			pri_line_d <= crtc_line;
			pri_adj_d  <= crtc_adj;
			pri_valid  <= 1'b1;
		end
	end

	reg [5:0] intcnt_reg, intcnt_next;
	reg [4:0] hcnt_reg, hcnt_next;
	assign SNAP_INKSEL = inksel;
	assign SNAP_HROMEN = hromen;
	assign SNAP_LROMEN = lromen;
	assign SNAP_INTCNT = intcnt_reg;
	assign SNAP_HCNT = hcnt_reg;
	reg [3:0] hdelay_reg;

	reg  vsync_d;             // u803
	wire hsync_n = ~pri_hs_d; // u801 (GA-side 1-character-delayed HSYNC)
	reg  hsync_n_d;
	reg  vsync_o_d;           // u812
	reg  irqack_rst;

	//------------------------------------------------------------------
	// Snapshot seed for the hcnt VSYNC delay chain.
	//
	// A raw VSYNC rise clears hcnt[4:1], then hcnt walks 00 -> 01 -> 06 on the
	// falling edges of the delayed HSYNC. VSYNC_O and the interrupt-counter
	// resynchronisation rise at 06. Header B2 counts down to that event:
	//   B2 = 2 -> no HSYNC seen yet     -> hcnt 00, next 01
	//   B2 = 1 -> one HSYNC seen        -> hcnt 01, next 06
	//   otherwise                       -> the parked terminal state 1E
	// syncgen_sync uses the same rule. A restore late in VSYNC skips that
	// frame's VSYNC_O; header B3 already holds the resynchronised count.
	// hcnt_next is computed from the seed on the same edge, because a stale
	// value would jump the chain on the next HSYNC.
	//------------------------------------------------------------------
	wire [4:0] sna_hcnt_seed = (SNA_VSDELAY == 2'd2) ? 5'h00 :
	                           (SNA_VSDELAY == 2'd1) ? 5'h01 : 5'h1E;

	// Edge detectors. A restore loads the sync histories with the header
	// levels. While pri_valid is low, hsync_n_d follows ~HSYNC_I, so the first
	// refill of pri_hs_d cannot create a falling edge.
	always @(posedge clk) begin
		if (SNA_LOAD) begin
			hsync_n_d <= ~SNA_HS;
			vsync_d   <= SNA_VS;
			vsync_o_d <= 1'b0;
		end
		else begin
			hsync_n_d <= pri_valid ? hsync_n : ~HSYNC_I;
			if (CCLK_EN_N) begin
				vsync_d   <= VSYNC_I;
				vsync_o_d <= VSYNC_O_int;
			end
		end
	end

	wire hcnt_cnt   = pri_valid & ~hsync_n_d & hsync_n;
	wire intcnt_cnt = hcnt_cnt;

	// hcnt with its reset overrides. The VSYNC reset clears hcnt[4:1] only.
	// HARDWARE VERIFIED [ASIC-VSYNC-PARITY]: an even HSYNC count before VSYNC
	// gives one line more than an odd one (ACCC FR v1.11 §16.2.2 p.166,
	// §16.2.5 p.168).
	// MODEL LIMIT [ASIC-VSYNC-PARITY]: hcnt[0] surviving the reset is the
	// inferred cause.
	wire [4:0] hcnt_comb_base = hcnt_cnt ? hcnt_next : hcnt_reg;
	wire hcnt_res0 = ~RESET_N | (hcnt_cnt & hcnt_next[2] & hcnt_next[3] & hcnt_next[4]);
	wire hcnt_res1 = VSYNC_I & ~vsync_d;

	reg [4:0] hcnt_comb;
	always @(*) begin
		hcnt_comb = hcnt_comb_base;
		if (hcnt_res0) hcnt_comb[0]   = 1'b0;
		if (hcnt_res1) hcnt_comb[4:1] = 4'd0;
	end

	// HARDWARE VERIFIED [ASIC-VSYNC-GATE]: C-VSYNC, and the interrupt
	// resynchronisation it triggers, last only while the CRTC VSYNC is active,
	// so R3h=1 gives neither and R3h=2 cuts the pulse short (ACCC FR v1.11
	// §16.2.2 p.165, §16.2.3 p.167).
	// MODEL LIMIT [ASIC-VSYNC-GATE]: the exact pin width below three lines is
	// derived from the delayed HSYNC.
	// VBLANK continues for its 26 HSYNC falls. The Type 4 (40226) profile uses
	// the same logic.
	wire VSYNC_O_int = hcnt_comb[2] & ~hcnt_comb[3] & ~hcnt_comb[4] & VSYNC_I;
	wire VBLANK_comb = ~(hcnt_comb[2] & hcnt_comb[3] & hcnt_comb[4]);

	// In the 40010 ripple chain, bit 2 clocks on the rise of bit 1
	// (GA40010/syncgen.v, U805/U810). Complementing bit 1 gives a binary
	// count, and complementing it again gives the encoding the reset and sync
	// taps use. So 00,01,06,07,...,1E count from 2 to 28 and park after 26
	// falls.
	wire [4:0] hcnt_in = SNA_LOAD ? sna_hcnt_seed : hcnt_comb;
	wire [4:0] binary_count = hcnt_in ^ 5'd2;
	always @(posedge clk) begin
		hcnt_reg  <= hcnt_in;
		hcnt_next <= (hcnt_in == 5'h1E) ? hcnt_in : ((binary_count + 5'd1) ^ 5'd2);
	end

	// Monitor HSYNC sequence (ACCC FR v1.11 §9.3.1 p.52, §9.3.3 p.53, §15.2.2
	// p.149, §16.2.2-16.2.3 pp.166-167), driven by the inverted delayed HSYNC.
	wire hdelay_res0 = hsync_n | hdelay_reg[3]; // u804
	wire hdelay_res1 = hsync_n;                 // u822

	reg hdelay_res0_d, hdelay2d;
	always @(posedge clk) begin
		if (SNA_LOAD) begin
			// Matches the hdelay_reg = 0 seed below: HSYNC_O is low, so the
			// next clock has no mode strobe and no trailing edge.
			hdelay_res0_d <= ~SNA_HS;
			hdelay2d      <= 1'b0;
		end
		else begin
			hdelay_res0_d <= hdelay_res0;
			hdelay2d      <= hdelay_comb[2];
		end
	end

	reg [3:0] hdelay_comb;
	reg mode_sync_en_w;
	always @(*) begin
		hdelay_comb  = hdelay_reg;
		mode_sync_en_w = ~hdelay_res0_d & hdelay_res0 & hdelay2d;
		if (hdelay_res0) hdelay_comb[2:0] = 3'd0;
		if (hdelay_res1) hdelay_comb[3]   = 1'b0;
	end
	assign MODE_SYNC_EN = mode_sync_en_w;

	always @(posedge clk) begin
		// The format does not serialise this phase, so restart the sequence.
		if (SNA_LOAD) hdelay_reg <= 4'd0;
		else if (hdelay_res0 | hdelay_res1) hdelay_reg <= hdelay_comb;
		else if (CCLK_EN_N) begin
			case (hdelay_comb)
			4'h0: hdelay_reg <= 4'h1;
			4'h1: hdelay_reg <= 4'h6;
			4'h6: hdelay_reg <= 4'h7;
			4'h7: hdelay_reg <= 4'h4;
			4'h4: hdelay_reg <= 4'h5;
			4'h5: hdelay_reg <= 4'h8;
			default: ;
			endcase
		end
	end

	assign HSYNC_O = hdelay_comb[2];
	assign SYNC_N  = ~(VSYNC_O_int ^ HSYNC_O);

	// Graphic-mode qualification, separate from the monitor and interrupt
	// shaping. All chips need a raw HSYNC of at least 2 us. The ASIC delays
	// its Gate Array interval by 1 us and limits it to 6 us (ACCC FR v1.11
	// §§9.3.1-9.3.3 pp.52-53). The request therefore stays open one character
	// after a valid raw fall, and a long pulse reaches its deadline 7 us after
	// the raw start.
	// asic_video changes HSYNC_I only on CCLK_EN_N or SNA_LOAD, so the edge
	// detector sees falls between CCLK enables.
	reg       mode_hsync_d, mode_tracking, mode_fell;
	reg [2:0] mode_elapsed;
	always @(posedge clk) begin
		ASIC_MODE_SYNC_EN <= 1'b0;
		if (reset) begin
			mode_hsync_d <= 1'b0;
			mode_tracking <= 1'b0;
			mode_fell <= 1'b0;
			mode_elapsed <= 3'd0;
		end
		else if (SNA_LOAD) begin
			mode_hsync_d  <= SNA_HS;
			mode_tracking <= 1'b0;
			mode_fell     <= 1'b0;
			mode_elapsed  <= 3'd0;
		end
		else begin
			mode_hsync_d <= HSYNC_I;
			if (HSYNC_I & ~mode_hsync_d) begin
				mode_tracking <= 1'b1;
				mode_fell <= 1'b0;
				mode_elapsed <= 3'd0;
			end
			else if (mode_tracking) begin
				if (~HSYNC_I & mode_hsync_d) begin
					if (mode_elapsed < 3'd2) mode_tracking <= 1'b0;
					else mode_fell <= 1'b1;
				end
				if (CCLK_EN_N) begin
					if (mode_fell | (mode_elapsed == 3'd6)) begin
						ASIC_MODE_SYNC_EN <= 1'b1;
						mode_tracking <= 1'b0;
						mode_fell <= 1'b0;
					end
					else mode_elapsed <= mode_elapsed + 3'd1;
				end
			end
		end
	end

	// Interrupt counter. It clears after 52 delayed HSYNC falls, on the
	// VSYNC_O rise and on RMR bit 4. A raster acknowledge or a PRI request
	// clears only bit 5. The VSYNC_O rise falls on the same delayed HSYNC
	// edge, so intcntclr_4 absorbs that line's count.
	wire intcnt52 = intcnt_cnt & intcnt_next[2] & intcnt_next[4] & intcnt_next[5];
	wire intcntclr_52_s = intcnt52;
	wire intcntclr_52_r = pri_hs_d;
	reg  intcntclr_52_hold;
	reg  intcntclr_52;
	// Reset-dominant latch: the delayed HSYNC forces the flag low, and the
	// count at its trailing edge sets it.
	always @(*) begin
		if (intcntclr_52_r)      intcntclr_52 = 1'b0;
		else if (intcntclr_52_s) intcntclr_52 = 1'b1;
		else                     intcntclr_52 = intcntclr_52_hold;
	end
	always @(posedge clk) intcntclr_52_hold <= SNA_LOAD ? 1'b0 : intcntclr_52;

	wire intcntclr_4 = VSYNC_O_int & ~vsync_o_d; // u817
	// A PRI request clears counter bit 5 as an acknowledge would, so a
	// re-enabled CPC-compatible interrupt cannot occur within 32 lines ([KT]).
	// The counter itself keeps counting.
	wire intcnt_res0 = intcntclr_52 | intcntclr_4 | irq_reset; // u833, plus the PRI request
	wire intcnt_res1 = intcnt_res0 | irqack_rst | raster_fire; // u833 + P3

	reg [5:0] intcnt_comb;
	always @(*) begin
		intcnt_comb = intcnt_reg;
		if (intcnt_res0) intcnt_comb[4:0] = 5'd0;
		else if (intcnt_cnt) intcnt_comb = intcnt_next;
		if (intcnt_res1) intcnt_comb[5] = 1'b0;
	end

	// B3 restores the current count. Derive the 52nd-line comparator's
	// successor and the overflow detector's history from that same count.
	wire [5:0] intcnt_in = SNA_LOAD ? SNA_INTCNT : intcnt_comb;
	always @(posedge clk) begin
		intcnt_reg  <= intcnt_in;
		intcnt_next <= intcnt_in + 6'd1;
	end

	// Only an acknowledge selected as raster may clear counter bit 5. A DMA
	// acknowledge can overlap the creation of a compatible request, and must
	// neither become a raster acknowledge nor reset the counter
	// [ASIC-DMA-ACK-RASTER]. The source is chosen at the start of each ASIC
	// acknowledge pulse and held for that pulse, as in asic_regs.
	wire irqack_s = ~(INT_N | IORQ_N | M1_N) & ack_raster_selected;
	wire irqack_r = M1_N;
	reg  irqack_hold;
	always @(*) begin
		if (irqack_s)      irqack_rst = 1'b1;
		else if (irqack_r) irqack_rst = 1'b0;
		else               irqack_rst = irqack_hold;
	end
	always @(posedge clk) irqack_hold <= SNA_LOAD ? 1'b0 : irqack_rst;

	//------------------------------------------------------------------
	// Programmable raster interrupt ([ARNOLD-REV §2.4]).
	//
	// PRI == 0: the 52-line counter requests the interrupt.
	//
	// PRI != 0: the counter keeps running but its request is masked. The
	// programmed request is the rising edge of
	//
	//     C = HSYNC_d && PRI != 0 &&
	//         (({1'b0, PRI} == line_d && !adj_d) || ({1'b0, PRI} == line && !adj))
	//
	// HSYNC_d, line_d ({VC5..VC0, RC2..RC0}) and adj_d are the CRTC outputs
	// delayed by one character (1 us). line, adj and PRI are live.
	//
	// HARDWARE VERIFIED [ASIC-PRI-COMPARE]: the request comes 1 us after raw
	// HSYNC starts, and also when a PRI write or a line change makes the
	// compare true while the delayed HSYNC is high.
	// MODEL LIMIT [ASIC-PRI-COMPARE]: the single delayed comparator is
	// inferred. It gives the two requests seen when raw HSYNC ends exactly at
	// the start of the PRI line.
	// HARDWARE VERIFIED [ASIC-PRI-LINE8]: line bit 8 is compared with 0, so
	// lines 256 and above never match.
	//
	// There is no request for a same-value write or for a level still held
	// after an acknowledge, because neither makes an edge. A line matches only
	// outside vertical adjustment. A request due from the last normal line
	// (line_d) can still land in the first adjustment character.
	//
	// asic_video changes HSYNC, line and adj on CCLK_EN_N. Sampling them on
	// the same strobe captures the character just finished. Reset and restore
	// hold the edge history high until one strobe has refilled the delayed
	// terms, so neither can create a request. A request already due inside a
	// restored HSYNC is dropped; header B4 carries any request already raised.
	//------------------------------------------------------------------

	reg       pri_c_q;
	wire pri_c = pri_hs_d && (pri != 8'd0) &&
	             ((({1'b0, pri} == pri_line_d) && !pri_adj_d) ||
	              (({1'b0, pri} == crtc_line) && !crtc_adj));
	always @(posedge clk) pri_c_q <= pri_valid ? pri_c : 1'b1;
	wire raster_fire = !reset && !SNA_LOAD && pri_valid && pri_c && !pri_c_q;

	// "Last acknowledge was raster" level for DCSR bit 7. It latches at the
	// start of each acknowledge from the request pending at that instant
	// (INT_N carries only raster requests) and holds until the next one.
	// Sampling later would see INT_N already released by the acknowledge. A
	// raster request after a DMA acknowledge must not set it, because the
	// handler's DCSR read must then take the DMA path.
	//
	// HARDWARE VERIFIED [ASIC-DMA-ACK-RASTER]: a DMA acknowledge preserves a
	// raster request that arrives while it is in progress.
	// INT_N stays high during the whole acknowledge, so irqack_s cannot take
	// the new request for the one being acknowledged. raster_fire_pending
	// holds the request and asserts it on the next cycle. Doing the same for
	// an MRER bit 4 clear is a modelling choice.
	wire int_reset = irq_reset | irqack_rst;
	wire int_ack_active = int_reset | intack;
	wire classic_ack_active = int_reset | (intack & ack_raster_selected);

	// Compatible request: falling edge of counter bit 5. The 52-line wrap and
	// the VSYNC resynchronisation both happen on a delayed HSYNC fall, so both
	// assert INT_N one clock after CCLK_EN_N [ASIC-HSYNC-DEFER].
	reg  cnt5; // counter top bit, delayed one clk (block below drives it)
	wire classic_fire = (pri == 8'd0) && ~intcnt_comb[5] & cnt5;

	// PRI replaces delivery of the CPC-compatible request ([ARNOLD-REV §2.4];
	// [KT]: "When the ASIC raster interrupt is active, there are no interrupts
	// caused by the standard CPC raster int").
	// HARDWARE VERIFIED [ASIC-PRI-MASK]: PRI masks a pending compatible
	// request without clearing it, and PRI=0 exposes it again.
	// The two requests therefore need separate latches. A programmed request
	// holds until an acknowledge or MRER clear, even if PRI changes. A raster
	// acknowledge clears both latches. A DMA acknowledge preserves the
	// compatible one.
	reg  classic_int_n;
	reg  programmed_int_n;
	assign INT_N = programmed_int_n & (classic_int_n | (pri != 8'd0));

	reg  raster_fire_pending;

	reg  intack_d;
	reg  ack_raster;
	// On the first edge use the live request, as asic_regs does, then hold it.
	// last_raster cannot serve here: it describes the first pulse of an M1
	// window, while vector selection and clearing happen on every pulse.
	wire ack_raster_selected = intack_d ? ack_raster : !INT_N;
	reg  raster_ack_seen;
	reg  last_raster;
	always @(posedge clk) begin
		intack_d <= intack;
		if (reset || SNA_LOAD) ack_raster <= 1'b0;
		else if (intack && !intack_d) ack_raster <= !INT_N;

		// Board shaping can produce two ASIC pulses within one CPU M1. Keep
		// the first pulse's source for the software handler. Vector selection
		// and DMA auto-clear still see both pulses.
		if (reset || SNA_LOAD || M1_N) raster_ack_seen <= 1'b0;
		else if (intack && !intack_d)  raster_ack_seen <= 1'b1;

		// asic_regs holds a restored DCSR bit 7 (CPC+ chunk byte 8DF) until
		// the first acknowledge, so this level needs no snapshot input.
		// HARDWARE VERIFIED [ASIC-DCSR-B7]: bit 7 is 1 after power-on, before
		// any interrupt, and only an interrupt acknowledge changes it.
		if (reset)                                        last_raster <= 1'b1;
		else if (SNA_LOAD)                                last_raster <= 1'b0;
		else if (intack && !intack_d && !raster_ack_seen) last_raster <= !INT_N;
	end
	assign int_last_raster = last_raster;

	always @(posedge clk) begin
		cnt5 <= intcnt_in[5];
		if (SNA_LOAD) begin
			// Header B4 only says that an interrupt is pending. The
			// motherboard works out whether the Gate Array or the DMA raised
			// it and passes this module's part. The snapshot has no field for
			// a masked compatible request. PRI is already restored, so give
			// the request to the mechanism that PRI selects.
			classic_int_n       <= ~(SNA_INT && (pri == 8'd0));
			programmed_int_n    <= ~(SNA_INT && (pri != 8'd0));
			raster_fire_pending <= 1'b0;
		end
		else begin
			if (reset) begin
				raster_fire_pending <= 1'b0;
			end
			else if (int_ack_active) begin
				if (raster_fire) raster_fire_pending <= 1'b1;
			end
			else begin
				raster_fire_pending <= 1'b0;
			end

			if (int_ack_active) begin
				if (classic_ack_active) classic_int_n <= 1'b1;
				else if (classic_fire)  classic_int_n <= 1'b0;
				programmed_int_n <= 1'b1;
			end
			else if (raster_fire_pending | raster_fire) begin
				programmed_int_n <= 1'b0;
			end
			else if (classic_fire) begin
				classic_int_n <= 1'b0;
			end
		end
	end

	assign VSYNC_O = VSYNC_O_int;
	assign VBLANK  = VBLANK_comb;

endmodule
