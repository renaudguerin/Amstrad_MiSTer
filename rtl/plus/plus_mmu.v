// Amstrad Plus cartridge MMU (P0): cartridge window paging and the CPU-side
// read bridge to plus_cartridge_memory.
//
// Behaviour implemented from published ASIC references:
//
//   High window cartridge fallback (&C000-&FFFF), selected by the ROM-select port (any I/O
//   write with A13=0, mirroring the classic MMU's alias decode):
//     128-255 -> physical cartridge page value[4:0]
//     GX4000, any value < 128 -> page 1 (no disc-select hardware)
//     otherwise value == 7 -> page 3 (AMSDOS)
//     value == 0 (reset ROM select) -> /EXP low: page 1, high: page 3
//     remaining 1..127 -> page 1 (BASIC)                        (§11, §12)
//
//   Low window position/page from RMR2 (Gate Array port pattern 101xxxxx).
//   While the ASIC is locked the write is left to the Gate Array's MRER
//   handling, exactly as the reference describes. Position code 11 means
//   "low ROM at &0000 with ASIC page at &4000-&7FFF"; the ASIC-page-enable
//   flag is captured here but consuming it (backing the ASIC page) is P2
//   scope.                                                    (§1, §2, §11)
//
//   Both cartridge windows are gated by the same Gate Array ROM-enable term
//   the classic MMU applies to its ROM windows, so MRER ROM-disable lets
//   RAM show through, as upstream.
//
// exp_n is sampled live whenever ROM-select 0 resolves through its rule.
// Low selects BASIC page 1 and high selects disc page 3. Amstrad.sv ties
// plus_exp_n low for BASIC. sim/plus/plus_mmu_test.cpp exercises the live
// decoder with both input levels.
//
// Read bridging: a bus read hitting a cartridge window claims the held
// request/acknowledge CPU port of the memory service, holds the Z80 in WAIT
// until the SDRAM admits the read, and owns the CPU data mux until the bus
// cycle ends.
//
// The Gate Array/ASIC READY output is the only CPU wait source on the real
// machine, and it treats ROM like RAM: "the Z80 always runs at the same
// speed, regardless of the type of memory being accessed" (CPCWiki "Gate
// Array", bus arbitration). The FPGA SDRAM latency must
// therefore stay hidden. Holding WAIT until the data itself returned made it
// visible: a read whose MREQ starts two master clocks into a microsecond
// still had the stall up at the only WAIT sample inside READY and lost a
// whole microsecond. The d5-cart-timing fixture in sim/plus/d5_boot_test.cpp
// first measured 128 and 256 ticks for cartridge NOP and LD HL,nn (ae46b4a).
// It now requires 64 and 192 ticks respectively.
// Admission is early enough: from the grant edge sdram.v returns the byte in
// six clocks, and it reaches cart_dout three clocks later. cart_granted is
// seen here one clock after the grant and cart_stall falls the clock after
// that, so the first WAIT sample that can see it high is three clocks after
// the grant. T80pa latches an opcode on the next CEN_p (eight clocks later at
// 64 MHz) and other read data one CEN_n later still, i.e. at least eleven
// clocks after the grant, after the byte is on cart_dout. A read the SDRAM
// has not yet admitted (refresh or another client holding the slot) keeps
// the stall, so contention stays safe.
//
// cart_dout is captured one edge after cart_ready because the service
// registers data and completion on the same edge. A watchdog releases the
// stall with open-bus FF if the read is never admitted once the cartridge
// service is quiescent, so a wedged backend cannot hang the machine. After a
// grant the stall is already down: the watchdog then only ends the logical
// cycle, and correctness relies on sdram.v completing every admitted slot. A legitimate
// atomic load resets that watchdog and may hold the CPU until publication.
// Dropping cart_valid explicitly cancels the logical
// request; the service drains any physical SDRAM request without returning its
// stale completion. The Z80 deasserts MREQ/RD between bus cycles, which is
// what terminates the ownership window.
//
// Sources are the reference sections cited above; this module implements no
// CRTC behaviour, so no Compendium attribution applies.

module plus_mmu
(
	input             clk,
	input             reset,

	input             plus_mode,
	input             gx4000,

	// Z80 bus visibility (io_rd/io_wr = IORQ & RD/WR, mem_rd = MREQ & RD)
	input             io_rd,
	input             io_wr,
	input             mem_rd,
	input      [15:0] A,
	input      [7:0]  D,

	// Gate Array ROM enable, active high (the top-level `romen`)
	/* verilator lint_off UNUSEDSIGNAL */
	input             rom_en,
	/* verilator lint_on UNUSEDSIGNAL */

	// expansion-port /EXP level: low = BASIC, high = disc at ROM 0
	input             exp_n,

	// expansion ROM board: presence at romsel[4:0] and the qualified read
	input             board_present,
	output            board_read,

	// cartridge memory service CPU port (held request/acknowledge)
	output            cart_valid,
	output reg  [4:0] cart_page,
	output reg [13:0] cart_offset,
	input             cart_ready,
	input             cart_granted,
	input      [7:0]  cart_data,
	input             cart_busy,

	// result side
	output reg        cart_own,    // this read cycle belongs to the cartridge
	output reg        cart_stall,  // hold the Z80 in WAIT, active high
	output reg  [7:0] cart_dout,   // stable while cart_own

	// stored ASIC-page enable (RMR2 D4D3 = 11); consumed from P2 onward
	output reg        asic_page_on,

	// The single Plus ASIC lock state.  The Gate Array register file consumes
	// this same state when deciding whether a 101xxxxx write is MRER or RMR2;
	// keeping the detector here avoids two unlock machines drifting apart.
	output            asic_unlocked,

	input             sna_load,
	/* verilator lint_off UNUSEDSIGNAL */
	input      [7:0]  sna_rmr2,
	/* verilator lint_on UNUSEDSIGNAL */
	input             sna_unlock,
	// B8-5 slice A: ordinary Plus ROM controls from the SNA standard
	// header (0x40 multi-config bits 2/3 = lower/upper ROM disable,
	// 0x55 full ROM-select byte) and the CPC+ unlock sequence state
	// (0x8F7) accompanying sna_unlock (0x8F6 lock).
	/* verilator lint_off UNUSEDSIGNAL */
	input      [7:0]  sna_ga_config,
	/* verilator lint_on UNUSEDSIGNAL */
	input      [7:0]  sna_romsel,
	output     [7:0]  snap_romsel,
	output    [12:0]  snap_mapping,
	input      [4:0]  sna_seq_state
);

localparam [1:0] CART_IDLE    = 2'd0;
localparam [1:0] CART_WAIT    = 2'd1;
localparam [1:0] CART_CAPTURE = 2'd2;
localparam [1:0] CART_DONE    = 2'd3;

// Generous against the worst SDRAM slot starvation (a few slots, tens of
// clk_sys cycles); small enough to recover the CPU almost immediately.
localparam [15:0] STALL_TIMEOUT = 16'd1024;

// Net, not a variable: it is driven by the asic_unlock instance output and
// Quartus rejects variable connections for output ports.
wire       unlocked;
reg [1:0]  rmr2_pos;    // low-window position as A[15:14] compare code
reg [2:0]  rmr2_page;
reg [7:0]  romsel;
wire [5:0] snap_unlock_progress;
assign snap_romsel = romsel;
assign snap_mapping = {asic_page_on, rmr2_pos, rmr2_page, unlocked, snap_unlock_progress};

reg [1:0]  cart_state;
reg [15:0] stall_count;
reg        io_access_d;

// Top-level io_rd/io_wr are levels held for the whole Z80 transaction;
// convert them to one clk_sys strobe before feeding one-shot side effects.
wire io_access = io_wr | io_rd;
wire io_access_start = io_access & ~io_access_d;

always @(posedge clk) begin
	if (reset) io_access_d <= 1'b0;
	else       io_access_d <= io_access;
end

// Unlock-sequence detector: the published sequence rides writes to the CRTC
// register-select port, decoded as nCS=A14=0, R_nW=A9=0 and RS=A8=0 (the
// &BCxx range and aliases). On Plus hardware an IN on this port performs the
// same write with the live bus byte ([KT] Ports; asic-reference sections
// 4/13), so both I/O cycle directions reach the detector. plus_mode keeps
// classic software from arming it (review finding 5).
wire unlock_write = plus_mode & io_access_start &
                    ~A[14] & ~A[9] & ~A[8];

asic_unlock unlock_detector
(
	.clk(clk),
	.RESET_N(~reset),
	.write_strobe(unlock_write),
	.write_data(D),
	.unlocked(unlocked),
	.sna_load(sna_load),
	.sna_unlock(sna_unlock),
	.sna_seq_state(sna_seq_state),
	.snap_unlock_progress(snap_unlock_progress)
);

// Do not let the Plus lock status act as a classic-mode control input if the
// model selector is changed without a reset.  The raw detector state remains
// in the child for diagnostics and for resuming Plus mode; this is the
// authoritative state exposed to the other Plus blocks.
assign asic_unlocked = plus_mode & unlocked;

reg        lromen;
reg        hromen;

// Window decode
wire low_hit    = plus_mode & ~lromen & (A[15:14] == rmr2_pos);
wire high_hit   = plus_mode & ~hromen & (A[15:14] == 2'b11);
// Arnold V issue 1.5 §2.8: ROMDIS takes priority even over the disc ROM.
// This board fully decodes slots 0..31. Suppress the request itself so
// an external read cannot advance a CRO cartridge command sequence.
assign board_read = mem_rd & high_hit & ~gx4000 & (romsel[7:5] == 3'd0) & board_present;
wire window_hit = mem_rd & (low_hit | high_hit) & ~board_read;
// End the logical request on the same edge the bus cycle is abandoned.
assign cart_valid = (cart_state == CART_WAIT) && window_hit && !reset &&
                    (cart_busy || stall_count != STALL_TIMEOUT || cart_ready);

// High-window physical page (see header table). Sampled live.
reg [4:0] high_page;
always @(*) begin
	if (romsel >= 8'd128)    high_page = romsel[4:0];
	else if (gx4000)         high_page = 5'd1;
	else if (romsel == 8'd7) high_page = 5'd3;
	else if (romsel == 8'd0) high_page = exp_n ? 5'd3 : 5'd1;
	else                     high_page = 5'd1;
end

// RMR2 and ROM-select capture
always @(posedge clk) begin
	if (reset) begin
		rmr2_pos     <= 2'b00;
		rmr2_page    <= 3'd0;
		asic_page_on <= 1'b0;
		romsel       <= 8'h00;
		lromen       <= 1'b0;
		hromen       <= 1'b0;
	end
	else if (sna_load) begin
		rmr2_pos     <= (sna_rmr2[4:3] == 2'b11) ? 2'b00 : sna_rmr2[4:3];
		rmr2_page    <= sna_rmr2[2:0];
		asic_page_on <= (sna_rmr2[4:3] == 2'b11);
		// Ordinary header ROM controls (SNA 0x40 multi-config bit 2 =
		// lower disable, bit 3 = upper disable; 0x55 full ROM-select
		// byte), alongside the existing RMR2/unlock restore.
		lromen       <= sna_ga_config[2];
		hromen       <= sna_ga_config[3];
		romsel       <= sna_romsel;
	end
	else begin
		// RMR2 is a Gate-Array port payload; the Plus IN=OUT trap applies
		// exactly as it does to PENR/INKR/RMR in asic_ga_timing.  While the
		// ASIC is locked, 101xxxxx is the old CPC MRER decode (bit 5 is
		// ignored), so the local window gates must mirror that write too.
		// Sources: published ASIC references sections 1-2 and
		// Amstrad CPC Gate Array reference, "Rom configuration
		// selection" (classic MRER bit 5 is unused).
		if (plus_mode && io_access_start && !A[15] && A[14]) begin
			if ((D[7:5] == 3'b101) && unlocked) begin
				// RMR2: D4D3 position (11 => &0000 + ASIC page on), D2-D0 page
				rmr2_pos     <= (D[4:3] == 2'b11) ? 2'b00 : D[4:3];
				rmr2_page    <= D[2:0];
				asic_page_on <= (D[4:3] == 2'b11);
			end
			else if ((D[7:5] == 3'b100) ||
			         ((D[7:5] == 3'b101) && !unlocked)) begin
				// MRER: D2=lower ROM disable, D3=upper ROM disable.
				// The 101 alias is active only while locked.
				lromen <= D[2];
				hromen <= D[3];
			end
		end

		if (io_wr && !A[13]) begin
			romsel <= D;
		end
	end
end

// Cartridge read bridge
always @(posedge clk) begin
	if (reset) begin
		cart_state  <= CART_IDLE;
		cart_page   <= 5'd0;
		cart_offset <= 14'd0;
		cart_own    <= 1'b0;
		cart_stall  <= 1'b0;
		cart_dout   <= 8'hFF;
		stall_count <= 16'd0;
	end
	else begin
		case (cart_state)
			CART_IDLE: begin
				cart_own    <= 1'b0;
				cart_stall  <= 1'b0;
				stall_count <= 16'd0;
				if (window_hit) begin
					cart_page   <= low_hit ? {2'b00, rmr2_page} : high_page;
					cart_offset <= A[13:0];
					cart_own    <= 1'b1;
					cart_stall  <= 1'b1;
					cart_state  <= CART_WAIT;
				end
			end

			CART_WAIT: begin
				// Later assignments in this state still win.
				if (cart_granted)
					cart_stall <= 1'b0;
				if (cart_ready) begin
					cart_state <= CART_CAPTURE;
				end
				else if (!window_hit) begin
					cart_stall <= 1'b0;
					cart_dout  <= 8'hFF;
					cart_state <= CART_IDLE;
				end
				else if (cart_busy) begin
					// Clearing/loading is bounded but intentionally far longer
					// than a normal SDRAM read. It is not a wedged backend.
					stall_count <= 16'd0;
				end
				else if (stall_count == STALL_TIMEOUT) begin
					// The bus cycle vanished underneath us, or the backend
					// never answered: release with open-bus data instead of
					// hanging the machine.
					cart_stall <= 1'b0;
					cart_dout  <= 8'hFF;
					cart_state <= window_hit ? CART_DONE : CART_IDLE;
				end
				else begin
					stall_count <= stall_count + 16'd1;
				end
			end

			CART_CAPTURE: begin
				// The service registers data and completion on the same
				// edge, so the data is sampled on this following edge.
				cart_dout  <= cart_data;
				cart_stall <= 1'b0;
				cart_state <= CART_DONE;
			end

			CART_DONE: begin
				if (!window_hit) begin
					cart_own   <= 1'b0;
					cart_state <= CART_IDLE;
				end
			end
		endcase
	end
end

// Quartus maps these synthesizable initial values to FPGA power-up state.
// `unlocked` belongs to the asic_unlock instance and starts locked.
initial begin
	rmr2_pos     = 2'b00;
	rmr2_page    = 3'd0;
	asic_page_on = 1'b0;
	romsel       = 8'h00;
	lromen       = 1'b0;
	hromen       = 1'b0;
	cart_state   = CART_IDLE;
	cart_page    = 5'd0;
	cart_offset  = 14'd0;
	cart_own     = 1'b0;
	cart_stall   = 1'b0;
	cart_dout    = 8'hFF;
	stall_count  = 16'd0;
end

endmodule
