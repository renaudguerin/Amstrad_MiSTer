// Amstrad Plus cartridge MMU: cartridge window paging and the CPU read bridge
// to plus_cartridge_memory.
//
// High window (&C000-&FFFF), selected by the ROM-select port (any I/O write
// with A13=0, as in the classic MMU):
//   128-255              cartridge page value[4:0]
//   GX4000, below 128    page 1 (it has no disc ROM select)
//   7                    page 3 (AMSDOS)
//   0 (value at reset)   /EXP low: page 1, /EXP high: page 3
//   other 1..127         page 1 (BASIC)
//
// RMR2 selects the low cartridge page and its position. Position 11 places the
// low ROM at &0000 and maps the ASIC page at &4000-&7FFF. While locked,
// 101xxxxx writes are aliases of MRER. The local MRER copies gate each window
// separately, including a relocated low ROM. See low_hit and high_hit below
// (Arnold V specification §2.8).
//
// /EXP is sampled live whenever ROM select 0 is used: low selects BASIC, high
// selects the disc ROM. Amstrad.sv ties it low for BASIC.
//
// Read bridge: a read that hits a cartridge window requests the byte from the
// memory service, holds the Z80 in WAIT until the SDRAM admits the read, and
// owns the CPU data bus until the bus cycle ends.
//
// On the real machine only READY makes the CPU wait, and it treats ROM like
// RAM: "the Z80 always runs at the same speed, regardless of the type of
// memory being accessed" (CPCWiki, "Gate Array"). The SDRAM latency must stay
// hidden. WAIT must therefore drop when the read is admitted. If it lasted
// until the data returned, a read whose MREQ starts two clocks into a
// microsecond would miss the only WAIT sample inside READY and lose a whole
// microsecond. sim/plus/d5_boot_test.cpp (d5-cart-timing) requires 64 clocks
// for a cartridge NOP and 192 for LD HL,nn.
//
// This is early enough:
// - After the grant, sdram.v returns the byte in six clocks and it reaches
//   cart_dout three clocks later.
// - cart_stall falls so that the first WAIT sample able to see it is three
//   clocks after the grant.
// - T80pa latches an opcode eight clocks after that sample, and other read
//   data later still, so at least eleven clocks after the grant.
// A read that is not yet admitted, because of a refresh or another client,
// keeps the stall.
//
// cart_dout is captured one clock after cart_ready, because the service
// registers data and completion together. If the read is never admitted while
// the service is idle, a watchdog releases the stall with FF so that the
// machine cannot hang. A cartridge load in progress restarts the watchdog and
// may hold the CPU until it finishes. After a grant the stall is already down,
// and the bridge relies on sdram.v completing every admitted read.
// Dropping cart_valid cancels the request, and the service discards the late
// result. The Z80 releases MREQ/RD between bus cycles, which ends the
// ownership of the data bus.
//
// This module implements no CRTC behaviour, so no Compendium attribution
// applies.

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

	// expansion-port /EXP level: low = BASIC, high = disc at ROM 0
	input             exp_n,

	// expansion ROM board: presence at romsel[4:0] and the qualified read
	input             board_present,
	output            board_read,

	// ROMDIS from any other expansion that answers at this address
	input             ext_romdis,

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

	// ASIC page enable (RMR2 D4:D3 = 11)
	output reg        asic_page_on,

	// The only copy of the Plus ASIC lock state. The Gate Array registers use
	// it to decide whether a 101xxxxx write is MRER or RMR2.
	output            asic_unlocked,

	input             sna_load,
	/* verilator lint_off UNUSEDSIGNAL */
	input      [7:0]  sna_rmr2,
	/* verilator lint_on UNUSEDSIGNAL */
	input             sna_unlock,
	// ROM controls from the standard SNA header (40 bits 2/3 = lower/upper ROM
	// disable, 55 = ROM select) and the CPC+ unlock state (8F6 = lock, 8F7 =
	// sequence position).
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

// Unlock sequence detector. The sequence is written to the CRTC
// register-select port, decoded as A14=0, A9=0, A8=0 (&BCxx and its aliases).
// On a Plus an IN from this port writes the live bus byte too (Kevin Thacker,
// "Extra CPC Plus Hardware Information", Ports), so reads and writes both
// reach the detector. plus_mode keeps classic software from advancing it.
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

// The lock state must not affect a classic machine if the model is changed
// without a reset. The detector keeps its raw state; the other Plus blocks use
// this gated output.
assign asic_unlocked = plus_mode & unlocked;

reg        lromen;
reg        hromen;

// Window decode
wire low_hit    = plus_mode & ~lromen & (A[15:14] == rmr2_pos);
wire high_hit   = plus_mode & ~hromen & (A[15:14] == 2'b11);
// ROMDIS has priority even over the disc ROM (Arnold V specification issue
// 1.5, §2.8). This board decodes slots 0..31. Suppress the request itself, so
// that a read from the board cannot advance a CRO command sequence.
assign board_read = mem_rd & high_hit & ~gx4000 & (romsel[7:5] == 3'd0) & board_present;
// MODEL LIMIT [ASIC-ROMDIS-MF2]: a Multiface pulls the same ROMDIS line and
// disables the cartridge wherever it is mapped.
wire window_hit = mem_rd & (low_hit | high_hit) & ~board_read & ~ext_romdis;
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
		// ROM controls from the SNA header: 40 bit 2 = lower ROM disable, bit
		// 3 = upper ROM disable, 55 = ROM select.
		lromen       <= sna_ga_config[2];
		hromen       <= sna_ga_config[3];
		romsel       <= sna_romsel;
	end
	else begin
		// RMR2 is written through the Gate Array port, where an IN also
		// performs a write on a Plus, as in asic_ga_timing. While the ASIC is
		// locked, 101xxxxx is the old MRER decode, which ignores bit 5, so
		// these copies must follow that write too.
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
					// A load in progress takes far longer than an SDRAM read,
					// but it is not a hung service.
					stall_count <= 16'd0;
				end
				else if (stall_count == STALL_TIMEOUT) begin
					// The bus cycle ended early, or the service never
					// answered. Release the CPU with FF instead of hanging the
					// machine.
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
