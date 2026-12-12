//============================================================================
//  Amstrad Plus ASIC (AMS40489) — locked-ASIC Gate Array support path:
//  bus sequencer, CPU/memory strobes, sync filtering and interrupt
//  generation, and the legacy Gate Array register file.
//
//  Architecture role (the Plus architecture contract §2/§5 Risk 1, decision
//  recorded 2026-08-24): in Plus mode the Z80/SDRAM timing contract that the
//  classic path receives from the ga40010 netlist is reproduced HERE,
//  behaviourally, so no netlist-derived Gate Array personality runs in the
//  Plus path. Rasterisation itself lives in rtl/plus/asic_video.v; this
//  module provides everything else ga40010 provided: the 16 MHz sequencer,
//  CCLK/PHI/READY/RAS/CAS generation, the monitor-side sync shaper, the
//  52-line interrupt counter, and the legacy GA registers (INKR/BORDER/RMR)
//  that drive asic_video's GAMODE/BORDER_I/INKR_I inputs.
//
//  The state machines follow the published Gate Array timing description in
//  "40010 simplified" V03 by Gerald (as does rtl/GA40010/ga40010.sv); this
//  is an independent synchronous expression written for the Plus stream,
//  licensed like its source. The differential bench
//  sim/plus/asic_ga_timing_diff_test.cpp pins the common bus/clock/ROM/mode
//  path cycle-exact against ga40010 and explicitly asserts the one-character
//  CRTC 3/4 deferred-HSYNC offset on HSYNC_O/VSYNC_O/SYNC_N/VBLANK
//  (including the R2+R3l == R0+1 VSYNC/HSYNC coincidence divergence).
//  Plus compatible delivery and DMA-ACK retention are checked against
//  Plus hardware separately. Register payload decoding (border/INKR/mode/
//  ROM mapping) also has directed vectors because ga40010 does not export
//  those registers for comparison.
//
//  Technical information sourced from the "Amstrad CPC CRTC Compendium"
//  by Longshot (CC BY-NC-ND 4.0).
//
//  Deliberate differences from ga40010:
//   - CRTC 3/4 (AMS40489 / AMS40226) defers the Gate-Array-side HSYNC by
//     1 us (one character clock) relative to C0 from VSYNC (ACCC v1.11 FR
//     §9.3.1 p.52, §15.2.2 p.149, §16.2.2 p.166). Because asic_video exports
//     the undelayed CRTC-internal HSYNC on CCLK_EN_N, this module registers
//     it by one character (pri_hs_d) and drives hcnt (VSYNC_O/VBLANK),
//     hdelay (HSYNC_O/MODE_SYNC_EN), intcnt (INT_N) and PRI from that single
//     GA-side HSYNC. Monitor sync outputs and compatible IRQ therefore trail
//     ga40010 by one character on ordinary frames, and a raw HSYNC ending at
//     C0=0 (R2+R3l == R0+1) ends at C0=1 on the GA side and counts after the
//     VSYNC reset. MODEL LIMIT (B26): PA7 V5/overlap photographs bound
//     compatible IRQ delivery to ~1 character after raw HSYNC fall and prove
//     DMA ACK retains a compatible request, without resolving sub-character
//     electrical phase.
//   - Snapshot (SNA) preload covers more than ga40010's: besides the register
//     file it seeds the sync/interrupt phase from the v3 header (B8-5).
//     Power-up values are defined constants rather than uninitialised
//     storage: border resets to 5'b10000 and RMR to 0 exactly as ga40010
//     resets them, and INKR entries plus ink select carry an explicit RTL
//     reset to 0 (ga40010 leaves those to FPGA power-up init); the
//     INKR/ink-select power-up value is a named unverified model assumption
//     (real ASIC power-up contents undocumented).
//   - Graphic-mode qualification (ASIC_MODE_SYNC_EN) handles the >=2 us
//     short-pulse bound on top of the ASIC's delayed window (§§9.3.1-9.3.3
//     pp.52-53); hdelay's MODE_SYNC_EN and all monitor sync/IRQ outputs
//     follow the unified 1-character-delayed GA-side HSYNC.
//   - No video-buffer/RGB section: asic_video owns rasterisation.
//   - No DISPEN input: only the omitted video buffer consumed it.
//   - No ``ifdef VERILATOR`` shadow domain: the *_sync variants this module
//     mirrors are already fully synchronous.
//============================================================================

module asic_ga_timing
(
	output [15:0] irq_taps,
	input        clk,
	input        cen_16,    // 16 MHz dot-clock enable (64 MHz / 4)
	input        fast,      // CPU won't WAIT speed hack (OSD no_wait)

	input        RESET_N,

	// Authoritative Plus ASIC lock state from plus_mmu.  A locked 101xxxxx
	// write is the legacy MRER alias; once unlocked it belongs exclusively to
	// RMR2 and must not update mode, ROM enables, or the IRQ-clear bit.
	// Source: published ASIC references sections 1-2; the classic
	// MRER bit-5 don't-care is also tabulated in
	// Amstrad CPC Gate Array reference, "Rom configuration selection".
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

	// ---- P3 programmable raster interrupt (reference §7) ----
	input  [7:0] pri,        // &6800 storage (asic_regs)
	input  [8:0] crtc_line,  // {VC5..VC0, RC2..RC0} from asic_video
	input        crtc_adj,   // vertical-adjust active: PRI never fires
	input        intack,     // acknowledge cycle (M1 low with IORQ low)
	output       int_last_raster, // persistent "last ack was raster" (DCSR b7)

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

	// ---- B8-3 accepted legacy palette write event (Arnold V §2.2 ----
	// secondary port: each accepted INKR write maps its 5-bit colour into
	// the palette entry at the pointer). inkr_en/border_en below already
	// ARE the accepted strobes (sequencer window + &7Fxx decode); they are
	// exposed here so the palette owner sees write EVENTS, not shadow
	// values. WR is combinational with the acceptance (reset-gated);
	// ADDR is canonical 0..15 pens / 16 border; DATA is the 5-bit HW
	// colour. inksel cannot change on the same cycle (ink_en vs
	// inkr/border are mutually exclusive on D[7:6]), so ADDR is coherent.
	// A future snapshot restore of the GA shadows must NOT drive WR, so a
	// restored 12-bit palette survives (B8-5 boundary).
	output        LEGACY_PAL_WR,
	output [4:0]  LEGACY_PAL_ADDR,
	output [4:0]  LEGACY_PAL_DATA,

	// ---- B8-5 snapshot apply ----
	//
	// SNA_LOAD is the sna_apply pulse and every input is a
	// SETTLED header value. Restoring the register file here deliberately
	// does NOT raise LEGACY_PAL_WR: a snapshot must not impersonate an
	// ordinary I/O write, so a CPC+ 12-bit palette survives the apply.
	//
	// The sync/interrupt state below is seeded from the serialized counters
	// AND from the settled raw sync levels, so the first clock after the
	// apply cannot manufacture an HSYNC or VSYNC edge that the file did not
	// contain (which would advance hcnt, reset the interrupt counter or fire
	// a spurious interrupt).
	input         SNA_MAP,       // Type 4 ROM enables at CPU start, before SNA_LOAD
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
	output [4:0]  SNAP_HCNT,

	// Core snapshot extension: exact post-edge sync/IRQ state (SNAP_GA_EXT
	// on save, SNA_GA_EXT on restore). Without it (foreign images) the
	// seeds below derive each field from the v3 counters.
	input         SNA_EXT_VALID,
	input  [47:0] SNA_GA_EXT,
	output [47:0] SNAP_GA_EXT
);

	wire reset = ~RESET_N;

	// Snapshot seeds: the extension or, without it, the v3 derivation
	// assembled at the end of this module (same layout as SNAP_GA_EXT).
	wire [47:0] gx;
	wire [47:0] sna_ga_derived;
	assign gx = SNA_EXT_VALID ? SNA_GA_EXT : sna_ga_derived;
	wire unused_sna_ga_reserved = |gx[47:46];


//----------------------------------------------------------------------
// Sequencer S: eight-phase ring advanced by cen_16. U204 restarts the
// ring from bit 1 on an interrupt-acknowledge-flavoured bus state and is
// simultaneously part of the normal counting term (S[6] & ~S[7]).
//----------------------------------------------------------------------

	reg [7:0] S;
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
// Legacy GA register file: port &7Fxx decode latching on the sequencer's
// register window (or immediately in fast/no-wait mode). IRQ reset is
// RMR bit 4. Power-up/reset values match the classic FPGA power-up state
// (ga40010 relies on init for these; here they are explicit RTL resets):
// INKR entries and ink select reset to 0 — the real-ASIC power-up contents
// are undocumented (named assumption, see header).
//----------------------------------------------------------------------

	reg [4:0] inksel;
	reg [4:0] border;
	reg [79:0] inkr; // entry k at [k*5 +: 5]
	reg       hromen, lromen, mode1, mode0;

	wire reg_latch = (S[0] & S[7]) | (fast & ~E244_N);
	wire reg_sel   = reg_latch & ~IORQ_N & ~A[15] & A[14] & M1_N;
	wire ink_en    = reg_sel & ~D[7] & ~D[6];
	wire border_en = reg_sel & ~D[7] &  D[6] &  inksel[4];
	// Locked 101xxxxx aliases MRER; unlocked 101xxxxx is RMR2 only (sources at
	// the plus_unlocked port declaration above).
	wire ctrl_en   = reg_sel &  D[7] & ~D[6] & (~plus_unlocked | ~D[5]);
	wire inkr_en   = reg_sel & ~D[7] &  D[6] & ~inksel[4];

	wire irq_reset = ctrl_en & D[4];

	// Explicit RTL resets for inksel/inkr: without these the power-up
	// values would be whatever the simulator/FPGA init gives them. Zero
	// matches the classic FPGA power-up state; the real ASIC power-up
	// contents are undocumented (named assumption, header comment above).
	// The !reset guards keep the reset dominant while leaving every write
	// a top-level if — the else-wrapped form trips an internal error in
	// older Verilator (5.020 V3Gate ICE).
	integer sna_i;
	always @(posedge clk) begin
		if (reset) border <= 5'b10000;
		else if (SNA_LOAD) border <= SNA_PALETTE[128 +: 5];
		else if (border_en) border <= D[4:0];

		if (reset) {hromen, lromen, mode1, mode0} <= 4'd0;
		else if (SNA_LOAD) {hromen, lromen, mode1, mode0} <= SNA_CONFIG[3:0];
		else if (SNA_MAP) {hromen, lromen} <= SNA_CONFIG[3:2];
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
// CRTC 3/4 (AMS40489 / AMS40226) defers the Gate-Array-side HSYNC by
// 1 us (one character clock) relative to C0 from VSYNC (ACCC v1.11 FR
// §9.3.1 p.52, §15.2.2 p.149, §16.2.2 p.166). asic_video exports the
// undelayed CRTC-internal HSYNC on CCLK_EN_N; sampling it on the same
// strobe (pri_hs_d) gives the single GA-side HSYNC that drives hcnt,
// hdelay, intcnt and PRI.
//
// hcnt walks a fixed 26-line sequence on each falling edge of the
// delayed GA-side HSYNC and parks at 5'h1E if no VSYNC arrives
// (lost-sync state). VSYNC_O (monitor C-VSYNC) is emitted while hcnt
// sits in 4..7; VBLANK (HCNTLT28) while it is NOT in 28..31 — the
// ASIC's vertical-blank window. hdelay reshapes the same delayed HSYNC
// into the monitor HSYNC_O with its own microsequence, keeping C-HSYNC
// at C0 = R2+3..R2+6 (FR §15.2.2 p.149) and phase-coherent with C-VSYNC
// inside SYNC_N. intcnt counts falls of that same delayed HSYNC and
// fires on the 52nd (or on the shaped VSYNC_O rising edge when bit 5 is
// set); RMR bit 4 or a source-qualified raster acknowledge clears the
// request.
//
// All of this free-runs on clk; the delayed HSYNC pipe and vsync edge
// detectors sample once per character (CCLK_EN_N).
//----------------------------------------------------------------------

	// Unified 1-character-delayed CRTC outputs (sampled on CCLK_EN_N,
	// exact 64-clock delay from asic_video's CLKEN-registered outputs).
	// Reset clears pri_hs_d; SNA_LOAD seeds it from header B0 bit 1
	// (raw CRTC HSYNC, since the SNA v3 format does not record the
	// 1-character GA pipe). Both clear pri_valid until the first CCLK_EN_N
	// refills the delayed terms, preventing reset or snapshot import from
	// manufacturing a falling edge or PRI request.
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
			pri_hs_d   <= gx[19];
			pri_valid  <= gx[20];
			pri_line_d <= gx[29:21];
			pri_adj_d  <= gx[30];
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
	// B8-5 snapshot phase seeds for the hcnt VSYNC-delay chain.
	//
	// hcnt walks 00 -> 01 -> 06 -> ... on each delayed GA-side HSYNC
	// falling edge and is forced to {0000,b0} at the raw VSYNC rising edge;
	// the shaped VSYNC_O (and with it the interrupt-counter re-sync,
	// intcntclr_4) rises when hcnt reaches 06. Two or three HSYNCs
	// therefore separate the raw VSYNC start from that re-sync, which is
	// exactly the "0..2, counts down to the reset action" B2 field (Plus
	// probe results, where the format's own prose is resolved against
	// Caprice32's runtime and loader):
	//   B2 = 2 -> no HSYNC seen yet     -> hcnt 00, next 01
	//   B2 = 1 -> one HSYNC seen        -> hcnt 01, next 06
	//   B2 = 0 -> delay already expired -> hcnt 06 while a raw VSYNC is still
	//             active (vsync_o_d seeded 1 so the re-sync does not fire a
	//             second time), otherwise the parked lost-sync state 1E.
	// hcnt_next is seeded with hcnt's successor because it is a registered
	// lookup: a stale value would jump the chain on the next HSYNC. B2 = 3 is
	// outside the documented range and falls into the B2 = 0 case.
	//------------------------------------------------------------------
	wire [4:0] sna_hcnt_seed = (SNA_VSDELAY == 2'd2) ? 5'h00 :
	                           (SNA_VSDELAY == 2'd1) ? 5'h01 :
	                           SNA_VS                ? 5'h06 : 5'h1E;
	wire [4:0] sna_hcnt_next_seed = (SNA_VSDELAY == 2'd2) ? 5'h01 :
	                                (SNA_VSDELAY == 2'd1) ? 5'h06 :
	                                SNA_VS                ? 5'h07 : 5'h1E;
	wire       sna_vsync_o_seed = (SNA_VSDELAY == 2'd0) & SNA_VS;

	// Edge detectors. On the apply edge the sync histories take the
	// SETTLED header levels; while pri_valid is low after reset/import,
	// hsync_n_d tracks ~HSYNC_I so the first CCLK_EN_N refill of pri_hs_d
	// cannot manufacture a spurious falling edge.
	always @(posedge clk) begin
		if (SNA_LOAD) begin
			hsync_n_d <= gx[16];
			vsync_d   <= gx[17];
			vsync_o_d <= gx[18];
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

	// Combinational hcnt with reset overrides, registered form follows.
	// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07, Plus Probe
	// Batch P2/9 (IMG_4419.HEIC) and P3/9 (IMG_4420.HEIC) under local/captures/plus-probe-20261207-hardware/;
	// ACCC FR v1.11 §15.2.2 p.149, §16.2.2 p.166, §16.2.5 p.167.
	// - P2/9: 8/8 cases (R2=50 R3l=12..15, R2=51 R3l=11..14) confirm +1 line
	//   (+08 8us ticks) between R3l=13/14 (R2=50) and R3l=12/13 (R2=51),
	//   settling the +1 us CRTC 3/4 deferred GA-side HSYNC (pri_hs_d).
	// - P3/9: 6/6 cases (R2=50, R3l=14/13, gaps 7/8/28) confirm +1 line for
	//   EVEN8 vs ODD7 and PARK28 == EVEN8 on both R3l=14 and R3l=13, settling
	//   hcnt[0] preservation across the 1-character hcnt_res1 reset window.
	// Regressions: sim/plus asic-vs-rephase, asic_ga_timing_diff_tests.
	wire [4:0] hcnt_comb_base = hcnt_cnt ? hcnt_next : hcnt_reg;
	wire hcnt_res0 = ~RESET_N | (hcnt_cnt & hcnt_next[2] & hcnt_next[3] & hcnt_next[4]);
	wire hcnt_res1 = VSYNC_I & ~vsync_d;

	reg [4:0] hcnt_comb;
	always @(*) begin
		hcnt_comb = hcnt_comb_base;
		if (hcnt_res0) hcnt_comb[0]   = 1'b0;
		if (hcnt_res1) hcnt_comb[4:1] = 4'd0;
	end

	// HARDWARE VERIFIED: original CPC 6128 Plus (CRTC Type 3), 2026-12-07,
	// Plus Probe Batch P4/9 (IMG_4421.HEIC), P5/9 (IMG_4422.HEIC) and P6/9
	// (IMG_4413.HEIC) under local/captures/plus-probe-20261207-hardware/; ACCC FR v1.11 §16.2.2 p.165,
	// §16.2.3 p.167. C-VSYNC pin output VSYNC_O (and its R52 resync edge
	// intcntclr_4 and SYNC_N XOR) is gated by live VSYNC_I: R3h=1 never
	// raises C-VSYNC and wraps at 0044 (P4/9, P5 scrolls slowly), while
	// R3h=2 truncates at VSYNC_I fall (P4/9 R2=40/R3l=13 & R2=46/R3l=14
	// resync 000C; P6 R2=40/R3l=15 scrolls slowly). VBLANK continues across
	// 26 delayed HSYNC falls. Classic Type 4 selects this same timing block
	// (rtl/Amstrad_motherboard.v); the French source includes Type 4.
	// MODEL LIMIT (B26): pin width below 3 lines is derived from deferred
	// pri_hs_d (10 us at R2=40/R3l=13, 8 us at R2=40/R3l=15 vs 11 us in FR
	// §16.2.2 p.165); P4-P6 observe R52 resync and CRT scroll, not exact pin
	// microseconds.
	// Regressions: sim/plus asic-vs-rephase, run/asic_ga_timing_diff_tests (d07),
	// sim/plus plus-batch-hardware (P4).
	wire VSYNC_O_int = hcnt_comb[2] & ~hcnt_comb[3] & ~hcnt_comb[4] & VSYNC_I;
	wire VBLANK_comb = ~(hcnt_comb[2] & hcnt_comb[3] & hcnt_comb[4]);

	always @(posedge clk) begin
		if (SNA_LOAD) begin
			hcnt_reg  <= gx[4:0];
			hcnt_next <= gx[9:5];
		end
		else begin
		hcnt_reg <= hcnt_comb;
		case (hcnt_comb)
		5'h00: hcnt_next <= 5'h01;
		5'h01: hcnt_next <= 5'h06;
		5'h06: hcnt_next <= 5'h07;
		5'h07: hcnt_next <= 5'h04;
		5'h04: hcnt_next <= 5'h05;
		5'h05: hcnt_next <= 5'h0A;
		5'h0A: hcnt_next <= 5'h0B;
		5'h0B: hcnt_next <= 5'h08;
		5'h08: hcnt_next <= 5'h09;
		5'h09: hcnt_next <= 5'h0E;
		5'h0E: hcnt_next <= 5'h0F;
		5'h0F: hcnt_next <= 5'h0C;
		5'h0C: hcnt_next <= 5'h0D;
		5'h0D: hcnt_next <= 5'h12;
		5'h12: hcnt_next <= 5'h13;
		5'h13: hcnt_next <= 5'h10;
		5'h10: hcnt_next <= 5'h11;
		5'h11: hcnt_next <= 5'h16;
		5'h16: hcnt_next <= 5'h17;
		5'h17: hcnt_next <= 5'h14;
		5'h14: hcnt_next <= 5'h15;
		5'h15: hcnt_next <= 5'h1A;
		5'h1A: hcnt_next <= 5'h1B;
		5'h1B: hcnt_next <= 5'h18;
		5'h18: hcnt_next <= 5'h19;
		5'h19: hcnt_next <= 5'h1E;
		default: ;
		endcase
		end
	end

	// Monitor HSYNC microsequence (ACCC v1.11 FR §9.3.1 p.52, §9.3.3 p.53,
	// §15.2.2 p.149, §16.2.2-16.2.3 pp.166-167): hsync_n is the inverted
	// 1-character-delayed GA-side HSYNC (pri_hs_d), so C-HSYNC (HSYNC_O)
	// sits at C0 = R2+3..R2+6 and stays phase-coherent with C-VSYNC inside
	// composite SYNC_N.
	wire hdelay_res0 = hsync_n | hdelay_reg[3]; // u804
	wire hdelay_res1 = hsync_n;                 // u822

	reg hdelay_res0_d, hdelay2d;
	always @(posedge clk) begin
		if (SNA_LOAD) begin
			// Consistent with the hdelay_reg = 0 seed below: HSYNC_O low, so
			// no mode-resync strobe and no shaped trailing edge next clock.
			hdelay_res0_d <= gx[14];
			hdelay2d      <= gx[15];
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
		// The monitor-side shaping phase is not serialized by the format:
		// deterministic restart of the microsequence.
		if (SNA_LOAD) hdelay_reg <= gx[13:10];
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

	// ASIC graphic-mode qualification is separate from monitor/IRQ shaping.
	// ACCC v1.11 FR §§9.3.1–9.3.3 pp.52–53: all chips require >=2us
	// raw HSYNC; the ASIC defers its GA interval by 1us and caps that
	// interval at 6us. Deriving the short-pulse bound from p.52 leaves
	// the request open one character after a valid raw fall; the long-
	// pulse raw start+7us deadline is charted in §9.3.3 p.53.
	// HSYNC_I is registered only on CCLK_EN_N or SNA_LOAD by asic_video;
	// edge detection therefore sees ordinary falls between CCLK enables.
	// Exact type3 mixed-byte pixel phase is unresolved (§9.3.4.1 p.54).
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
			// Capture samples just after the character edge. The decoder
			// consumes this registered event on the following clock.
			ASIC_MODE_SYNC_EN <= gx[45];
			mode_hsync_d  <= gx[31];
			mode_tracking <= gx[32];
			mode_fell     <= gx[33];
			mode_elapsed  <= gx[36:34];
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

	// Interrupt counter: cleared at 52 delayed GA-side HSYNC falls, on the
	// shaped VSYNC_O rising edge (which occurs on the same delayed HSYNC
	// fall, so intcntclr_4 naturally absorbs the reset line without a
	// separate pending token), by RMR bit 4, or (bit 5 only) by a raster
	// acknowledge or PRI fire.
	wire intcnt52 = intcnt_cnt & intcnt_next[2] & intcnt_next[4] & intcnt_next[5];
	wire intcntclr_52_s = intcnt52;
	wire intcntclr_52_r = pri_hs_d;
	reg  intcntclr_52_hold;
	reg  intcntclr_52;
	// Reset-dominant latch: while delayed HSYNC is asserted the clear
	// flag is forced low by that same delayed HSYNC; its trailing count sets it.
	always @(*) begin
		if (intcntclr_52_r)      intcntclr_52 = 1'b0;
		else if (intcntclr_52_s) intcntclr_52 = 1'b1;
		else                     intcntclr_52 = intcntclr_52_hold;
	end
	always @(posedge clk) intcntclr_52_hold <= SNA_LOAD ? gx[37] : intcntclr_52;

	wire intcntclr_4 = VSYNC_O_int & ~vsync_o_d; // u817
	// A PRI raster fire clears counter bit 5 as an acknowledge would, so a
	// re-enabled CPC-compatible interrupt cannot occur within 32 lines
	// (reference §7, [KT]). The counter itself keeps counting.
	wire intcnt_res0 = intcntclr_52 | intcntclr_4 | irq_reset; // u831
	wire intcnt_res1 = intcnt_res0 | irqack_rst | raster_fire; // u833 + P3

	reg [5:0] intcnt_comb;
	always @(*) begin
		intcnt_comb = intcnt_reg;
		if (intcnt_res0) intcnt_comb[4:0] = 5'd0;
		else if (intcnt_cnt) intcnt_comb = intcnt_next;
		if (intcnt_res1) intcnt_comb[5] = 1'b0;
	end

	always @(posedge clk) begin
		if (SNA_LOAD) begin
			// Header B3, the GA interrupt scanline counter (0..51). intcnt_next
			// is a registered successor, so it is seeded too: the 52nd-line
			// comparator reads it directly and a stale value would either lose
			// or duplicate the next interrupt.
			intcnt_reg  <= SNA_INTCNT;
			intcnt_next <= SNA_INTCNT + 6'd1;
		end
		else begin
			intcnt_reg  <= intcnt_comb;
			intcnt_next <= intcnt_comb + 6'd1;
		end
	end

	// Only an ACK selected as raster may arm the held counter clear. A DMA
	// ACK can overlap compatible creation; neither transition may reclassify
	// that ACK or reset the counter. Original-Plus evidence: Plus probe
	// results. Source selection matches asic_regs: delivered raster at each
	// ASIC ACK start, held for that pulse. DCSR first-pulse provenance is
	// separate.
	wire irqack_s = ~(INT_N | IORQ_N | M1_N) & ack_raster_selected;
	wire irqack_r = M1_N;
	reg  irqack_hold;
	always @(*) begin
		if (irqack_s)      irqack_rst = 1'b1;
		else if (irqack_r) irqack_rst = 1'b0;
		else               irqack_rst = irqack_hold;
	end
	always @(posedge clk) irqack_hold <= SNA_LOAD ? gx[38] : irqack_rst;

	//------------------------------------------------------------------
	// P3 programmable raster interrupt (reference §7, [ARNOLD-REV §2.4]).
	//
	// PRI == 0: the 52-line counter and VSYNC delay share the unified
	// 1-character-delayed GA-side HSYNC (pri_hs_d) with source-qualified
	// ACK clearing.
	//
	// PRI != 0: the counter KEEPS RUNNING but its interrupt assertion is
	// suppressed; the programmed request is the RISING EDGE of
	//
	//     C = HSYNC_d && PRI != 0 &&
	//         (({1'b0, PRI} == line_d && !adj_d) || ({1'b0, PRI} == line && !adj))
	//
	// where HSYNC_d, line_d ({VC5..VC0, RC2..RC0}) and adj_d are the CRTC
	// outputs delayed by exactly one character (1 us), line and adj are
	// live, and PRI is live. The line compare therefore spans the character
	// in which the line changes: HSYNC_d rising is judged against the old
	// line, and a line change while HSYNC_d is high is seen at once.
	// The leading 0 is a compared bit, not a don't-care: lines 256 and above
	// never match, so PRI=&37 fires on line 55 only and not on line 311 of
	// a 312-line frame (Copter 271's title palette chain; original-Plus
	// alias probe, 32 IRQs in all four cases). Cleared by CPU acknowledge
	// or MRER bit 4, shared with the classic path.
	//
	// This single comparator is the mechanism recorded in
	// Plus timing observations ("PRI delayed-comparator candidate");
	// AmSpirit matches every original-Plus probe screen, and it reproduces:
	//  - the ordinary request 1 us after raw HSYNC assertion at every width,
	//    including width 1 (probe 01; flat-plane markers ~136/135/139 dots at
	//    R3=3/6/11). Written accounts differ: [ARNOLD-REV] names the
	//    monitor HSYNC trailing edge, [KT] ~10 us;
	//  - a PRI write to the current line requesting while HSYNC_d is high,
	//    one character past raw HSYNC end (probe 04: writes C0 45..60 with
	//    HSYNC 49..59). FF2's palette chain relies on this (46->48 at C0=52
	//    of line 48, Plus probe results);
	//  - HSYNC crossing into the PRI line requests at its C0 0, including
	//    a raw HSYNC ending exactly at the line start (HSYNC_d is still high
	//    there); with R2=R0 line_d still holds the PRI line when HSYNC_d
	//    rises at the next line's C0 0 (probes 05-09: 1/2/2/2/2 requests;
	//    exact-end probes 19-20: AmSpirit 2/2, and the CRTC3 demo's plasma,
	//    sphere and Wolverine scenes at R2=50, R3=14 need that request);
	//  - no request from same-value writes or from a held level after ACK:
	//    there is no edge.
	// A line matches only outside vertical adjustment; a request due from
	// the last normal line (line_d) can still land in the first adjustment
	// character.
	//
	// asic_video's CRTC advances on CLKEN = CCLK_EN_N, and HSYNC/LINE/ROW/
	// ADJ change on that edge. Sampling them on the same strobe therefore
	// captures the value of the character just finished: an exact 64-clock
	// delay. Reset and snapshot import hold the edge history high until one
	// strobe has refilled the delayed terms from the restored counters, so
	// neither can manufacture a request (a request whose HSYNC_d rise was
	// already due inside a restored HSYNC is dropped; header B4 carries any
	// request the source machine had already raised).
	//
	// An ASIC raster fire also clears bit 5 of the 6-bit counter (as a
	// normal acknowledge does), so a later re-enabled CPC-compatible
	// interrupt cannot occur within 32 lines ([KT]).
	//------------------------------------------------------------------

	reg       pri_c_q;
	wire pri_c = pri_hs_d && (pri != 8'd0) &&
	             ((({1'b0, pri} == pri_line_d) && !pri_adj_d) ||
	              (({1'b0, pri} == crtc_line) && !crtc_adj));
	always @(posedge clk) pri_c_q <= pri_valid ? pri_c : 1'b1;
	wire raster_fire = !reset && !SNA_LOAD && pri_valid && pri_c && !pri_c_q;

	// Persistent last-ack-was-raster level for DCSR bit 7 (reference
	// section 9: set if the LAST INT acknowledge was raster). The level
	// latches at the START of each CPU acknowledge cycle from the raster
	// request pending at that instant (!INT_N: this module asserts INT_N
	// only for raster, classic or PRI) and holds until the next
	// acknowledge. In particular a raster fire AFTER a DMA acknowledge
	// must not set it: the handler's DCSR read then takes the DMA path
	// (Copter 271 title flash). Sampling at acknowledge start matters:
	// sampling later would see INT_N risen by the irqack path and
	// misread a raster acknowledge as empty.
	// CPU interrupt acknowledge or explicit reset active:
	// - int_reset: irq_reset (MRER bit 4 write) or irqack_rst (classic raster ack).
	// - intack: active CPU interrupt acknowledge cycle (/IORQ + /M1).
	// When a DMA interrupt acknowledge is in flight, intack is high while INT_N
	// (driven here) is initially 1'b1. If a raster_fire pulse coincides with
	// that window, holding INT_N high throughout prevents irqack_s from
	// falsely asserting and dropping the event. The fire is latched in
	// raster_fire_pending and pulled low on the cycle following deassertion.
	// (Modelling choice: MRER D4 clear during coincident fire similarly holds
	// programmed pending).
	// HARDWARE VERIFIED on CPC 6128 Plus, PA7 DMA overlap, 28 Sep 2026.
	// At s*-3 and s*-2 on all four pages, DMA0 (04) is followed by
	// raster (06). A DMA acknowledge must preserve the raster request.
	// See sim/plus/pa7_dma_overlap_test.py and the photos cited there.
	wire int_reset = irq_reset | irqack_rst;
	wire int_ack_active = int_reset | intack;
	wire classic_ack_active = int_reset | (intack & ack_raster_selected);

	// Compatible overflow uses the classic counter-bit falling-edge
	// detector on the unified 1-character-delayed GA-side HSYNC: both normal
	// 52-line wraps and VSYNC-rephase clears occur on pri_hs_d falls, so
	// both assert INT_N with the same 1-clock latency after CCLK_EN_N.
	// MODEL LIMIT (B26): PA7 V5/overlap photographs bound compatible IRQ
	// delivery to ~1 character after raw HSYNC fall and confirm DMA ACK
	// retains a compatible request; sub-character electrical phase below the
	// V5 probe resolution remains unmeasured.
	reg  cnt5; // counter top bit, delayed one clk (block below drives it)
	wire classic_fire = (pri == 8'd0) && ~intcnt_comb[5] & cnt5;

	// PRI replaces delivery of CPC-compatible requests (Arnold V section 2.4;
	// Extra CPC Plus Hardware Information, "When the ASIC raster interrupt
	// is active, there are no interrupts caused by the standard CPC raster int").
	// Keep the old CPC request while masked: a PRI=0 round trip without ACK
	// exposes it again in the AmSpirit pending-request discriminator. A shared
	// latch leaked that old request into Eerie Forest's first EI/JP(IX) exit.
	// A programmed request still holds until the existing ACK/MRER clear;
	// changing PRI must not clear it merely because its compare value changed.
	// Raster ACK clears both latches. DMA ACK preserves the compatible latch,
	// including when it is masked by PRI.
	reg  classic_int_n;
	reg  programmed_int_n;
	assign INT_N = programmed_int_n & (classic_int_n | (pri != 8'd0));

	reg  raster_fire_pending;

	reg  intack_d;
	reg  ack_raster;
	// Before the first sampling edge use the same live delivered source as
	// asic_regs. Afterwards hold it even if compatible delivery matures.
	// Do not use last_raster: it describes the first pulse in an M1 window,
	// whereas vector arbitration and clearing occur on every ASIC pulse.
	wire ack_raster_selected = intack_d ? ack_raster : !INT_N;
	reg  raster_ack_seen;
	reg  last_raster;
	always @(posedge clk) begin
		intack_d <= intack;
		if (reset) ack_raster <= 1'b0;
		else if (SNA_LOAD) ack_raster <= gx[44];
		else if (intack && !intack_d) ack_raster <= !INT_N;

		// Board shaping can produce two ASIC pulses within one CPU M1.
		// Preserve the first pulse's provenance for the software handler;
		// vector selection and DMA auto-clear still see both pulses.
		if (reset || SNA_LOAD || M1_N) raster_ack_seen <= 1'b0;
		else if (intack && !intack_d)  raster_ack_seen <= 1'b1;

		// DCSR bit 7's restored provenance lives in asic_regs (CPC+ chunk byte
		// 8DF bit 7, dcsr_stat) during idle before ACK; the first acknowledge
		// retires it there while this level takes over from the live pending
		// state, so no SNA-scoped term is needed here: a restored pending
		// raster holds INT_N low exactly like a live one.
		//
		// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-06 B20DCSR
		// (IMG_4399), B20PPR (IMG_4395), B20PAUSE (IMG_4396-4397), B20REPEAT
		// (IMG_4398), B20COLLIDE (IMG_4400) under
		// local/captures/hardware-session-2026-12-06/plus-6128plus/, and
		// 2026-12-07 Plus Probe Batch P7/9 Part 1 (IMG_4424.HEIC) under
		// local/captures/plus-probe-20261207-hardware/. P7/9 reads DCSR ~3 lines after cold reset (after the
		// 17-byte ASIC unlock loop, COLD0=80), after a pre-52-line PRI match
		// without ack (COLD1=80), and after 52 lines (COLD2=80), settling POR=1
		// directly without classic 52-line overflow dependency. Only an
		// interrupt acknowledge updates it (B19).
		// Regressions: sim/plus b20-dma-hardware, sim/plus plus-batch-hardware,
		// asic_pri_tests (pr01, pr06, pr15).
		if (reset)                                        last_raster <= 1'b1;
		else if (SNA_LOAD)                                last_raster <= gx[43];
		else if (intack && !intack_d && !raster_ack_seen) last_raster <= !INT_N;
	end
	assign int_last_raster = last_raster;

	always @(posedge clk) begin
		if (SNA_LOAD) begin
		// cnt5 is the delayed top counter bit and the classic overflow is
		// its FALLING edge: seeding it from the restored counter is what
		// stops the apply from manufacturing an interrupt on the next clock.
			cnt5  <= gx[39];
			// Header B4. It is an aggregate "an interrupt is pending" flag and
			// cannot say whether the GA or the ASIC DMA raised it; the caller
			// resolves that (see Amstrad_motherboard) and passes the part this
			// owner must hold.
			// The snapshot exposes only the delivered raster request, not a
			// masked CPC latch. PRI has settled during the CPC+ drain before
			// this apply pulse; attribute the request to that restored mechanism.
			classic_int_n       <= gx[40];
			programmed_int_n    <= gx[41];
			raster_fire_pending <= gx[42];
		end
		else begin
			cnt5 <= intcnt_comb[5];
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

	// Foreign-image seeds (the derivations documented at each owner) and the
	// extension layout. Bits 47:46 are zero.
	assign sna_ga_derived = {3'd0,                     // 47:46 reserved, 45 no mode event
		1'b0, 1'b0,                                   // 44:43 ack_raster, last_raster
		1'b0, ~(SNA_INT && (pri != 8'd0)),            // 42:41 raster pending, programmed
		~(SNA_INT && (pri == 8'd0)), SNA_INTCNT[5],   // 40:39 classic_int_n, cnt5
		1'b0, 1'b0,                                   // 38:37 irqack, intcntclr_52 holds
		3'd0, 1'b0, 1'b0, SNA_HS,                     // 36:31 mode tracking
		pri_adj_d, pri_line_d, 1'b0, SNA_HS,          // 30:19 PRI pipe (line kept)
		sna_vsync_o_seed, SNA_VS, ~SNA_HS,            // 18:16 edge detectors
		1'b0, ~SNA_HS, 4'd0,                          // 15:10 hdelay
		sna_hcnt_next_seed, sna_hcnt_seed};           // 9:0 hcnt
	assign SNAP_GA_EXT = {2'd0, ASIC_MODE_SYNC_EN, ack_raster, last_raster,
		raster_fire_pending, programmed_int_n, classic_int_n, cnt5,
		irqack_hold, intcntclr_52_hold,
		mode_elapsed, mode_fell, mode_tracking, mode_hsync_d,
		pri_adj_d, pri_line_d, pri_valid, pri_hs_d,
		vsync_o_d, vsync_d, hsync_n_d,
		hdelay2d, hdelay_res0_d, hdelay_reg,
		hcnt_next, hcnt_reg};

// Diagnostic startup taps. One register stage in cold_irq_observer.
assign irq_taps = {irqack_s,irqack_rst,intack,irq_reset,raster_fire_pending,
                   raster_fire,classic_fire,cnt5,classic_int_n,programmed_int_n,intcnt_reg};
endmodule
