// Amstrad Plus / GX4000 three-channel DMA sound engine
//
// Author: Gemini (Claude / Codex independent cross-provider review)
// Target: MiSTer FPGA (Quartus 17.0.2 target, DE10-Nano)
//
// Sources:
// - Arnold V specification §2.6 (automatic feeding of the sound generator)
// - Arnold V specification §2.7 (interrupt service)
// - Kevin Thacker, "Extra CPC Plus Hardware Information" (DMA opcodes)
//
// Attribution:
// Portions implementing documented Amstrad Plus ASIC behaviour follow
// the Amstrad Plus / Arnold V specifications.

module asic_dma (
	input  wire        clk,            // Master 64 MHz clock
	input  wire        reset,          // Synchronous active-high reset
	input  wire        cclk_en_p,      // 1 MHz character clock enable (rising phase)
	/* verilator lint_off UNUSEDSIGNAL */
	input  wire        cclk_en_n,      // 1 MHz character clock enable (falling phase)
	/* verilator lint_on UNUSEDSIGNAL */

	// Timing synchronization
	input  wire        hsync,          // CRTC HSYNC (active high)

	// Snapshot restore. sna_load reloads the live SARs from the settled
	// register file, restores the loop, pause and prescaler fields, and resets
	// the FSM and every pending transfer. The HSYNC history takes the restored
	// pin level, so restoring an active HSYNC does not look like a line edge.
	input  wire        sna_load,
	input  wire [11:0] sna_loop_cnt0,
	input  wire [11:0] sna_loop_cnt1,
	input  wire [11:0] sna_loop_cnt2,
	input  wire [15:0] sna_loop_addr0,
	input  wire [15:0] sna_loop_addr1,
	input  wire [15:0] sna_loop_addr2,
	input  wire [11:0] sna_pause_cnt0,
	input  wire [11:0] sna_pause_cnt1,
	input  wire [11:0] sna_pause_cnt2,
	input  wire [7:0]  sna_pause_presc0,
	input  wire [7:0]  sna_pause_presc1,
	input  wire [7:0]  sna_pause_presc2,
	input  wire        sna_hsync,

	output wire        snap_dma_idle,
	// Per channel: {prescaler, pause, loop address, loop count}.
	output wire [143:0] snap_dma_phase,

	// Channel register inputs from asic_regs
	input  wire [7:0]  sar0_lo,
	input  wire [7:0]  sar0_hi,
	input  wire [7:0]  ppr0,
	input  wire        sar0_wr,        // CPU SAR0 write strobe level
	input  wire        ppr0_wr,        // one-clock pulse: CPU wrote PPR0

	input  wire [7:0]  sar1_lo,
	input  wire [7:0]  sar1_hi,
	input  wire [7:0]  ppr1,
	input  wire        sar1_wr,        // CPU SAR1 write strobe level
	input  wire        ppr1_wr,        // one-clock pulse: CPU wrote PPR1

	input  wire [7:0]  sar2_lo,
	input  wire [7:0]  sar2_hi,
	input  wire [7:0]  ppr2,
	input  wire        sar2_wr,        // CPU SAR2 write strobe level
	input  wire        ppr2_wr,        // one-clock pulse: CPU wrote PPR2

	input  wire [2:0]  dcsr_ena,       // Channel enable bits from DCSR[2:0]

	// Feedback to asic_regs / DCSR
	output reg  [2:0]  dcsr_ena_clr,   // Pulse to clear channel enable on STOP
	output reg  [2:0]  dma_int_set,    // Pulse to set DCSR interrupt flag on INT
	output reg         dma_exec,       // DCSR bit 3: an execute cycle is in progress

	// Current SAR output for status/debug
	output wire [15:0] sar0_addr,
	output wire [15:0] sar1_addr,
	output wire [15:0] sar2_addr,

	// 16-bit RAM fetch interface
	output reg         ram_req,
	output reg  [15:0] ram_addr,
	input  wire [15:0] ram_data,       // word qualified by ram_ready
	input  wire        ram_ready,      // ram_data is the word at ram_word_addr
	input  wire [15:0] ram_word_addr,  // address captured with ram_ready and ram_data
	input  wire [7:0]  cpu_psg_addr,
	input  wire        cpu_ppi_access, // CPU is concurrently accessing the 8255
	input  wire        cpu_psg_write,  // Concurrent access writes a PSG register
	output reg         dma_load_owner,
	output reg         dma_load_busy,

	// PSG / AY-3-8912 interface
	output reg         psg_bdir,
	output reg         psg_bc1,
	output reg  [7:0]  psg_dout,
	output reg         psg_active
);

	// Internal channel state
	reg [15:0] sar_cur [0:2];
	reg [11:0] pause_cnt [0:2];
	reg [2:0]  pause_zero;
	reg [7:0]  prescaler_cnt [0:2];
	reg [2:0]  pause_load_ppr;
	reg [11:0] loop_cnt [0:2];
	reg [15:0] loop_addr [0:2];

	wire [2:0] ppr_wr = {ppr2_wr, ppr1_wr, ppr0_wr};
	wire [7:0] ppr_value [0:2];
	assign ppr_value[0] = ppr0;
	assign ppr_value[1] = ppr1;
	assign ppr_value[2] = ppr2;

	assign sar0_addr = sar_cur[0];
	assign sar1_addr = sar_cur[1];
	assign sar2_addr = sar_cur[2];

	// HARDWARE VERIFIED [ASIC-DMA-REPEAT]: REPEAT N runs the body N times (N=0
	// as 1), and in a combined REPEAT|LOOP word the LOOP is tested first and
	// the REPEAT then loads a new count and address.
	// MODEL LIMIT [ASIC-DMA-REPEAT]: the internal reload sequence and other
	// flag combinations are inferred.
	// loop_cnt holds the remaining backward branches, as the SNA format does.
	function [11:0] repeat_branches;
		input [11:0] iterations;
		begin
			repeat_branches = iterations == 12'd0 ? 12'd0 : iterations - 12'd1;
		end
	endfunction

	// HSYNC edge detection
	reg hsync_d;
	wire hsync_rising = hsync && !hsync_d;

	// Active channels for current scanline
	reg [2:0] active_ch;
	reg [2:0] fetch_open;
	reg [15:0] instr [0:2];

	// State machine definition (5-bit state encoding)
	localparam [4:0]
		ST_IDLE      = 5'd0,
		ST_DEAD      = 5'd1,
		ST_FETCH_FIRST = 5'd2,
		ST_EXEC0_A   = 5'd5,
		ST_EXEC0_B   = 5'd6,
		ST_EXEC0_C   = 5'd7,
		ST_EXEC0_D   = 5'd8,
		ST_EXEC0_E   = 5'd9,
		ST_EXEC0_F   = 5'd10,
		ST_EXEC0_G   = 5'd11,
		ST_EXEC0_H   = 5'd12,
		ST_EXEC1_A   = 5'd13,
		ST_EXEC1_B   = 5'd14,
		ST_EXEC1_C   = 5'd15,
		ST_EXEC1_D   = 5'd16,
		ST_EXEC1_E   = 5'd17,
		ST_EXEC1_F   = 5'd18,
		ST_EXEC1_G   = 5'd19,
		ST_EXEC1_H   = 5'd20,
		ST_EXEC2_A   = 5'd21,
		ST_EXEC2_B   = 5'd22,
		ST_EXEC2_C   = 5'd23,
		ST_EXEC2_D   = 5'd24,
		ST_EXEC2_E   = 5'd25,
		ST_EXEC2_F   = 5'd26,
		ST_EXEC2_G   = 5'd27,
		ST_EXEC2_H   = 5'd28,
		ST_DONE      = 5'd29,
		ST_WAIT_CCLK = 5'd30;

	reg [4:0] state;
	// A rising HSYNC claims this edge before the FSM advances. A pending word
	// is an open fetch, so the line is not idle.
	assign snap_dma_idle = (state == ST_IDLE) && !hsync_rising && !(|pend);
	genvar ch;
	generate
		for (ch = 0; ch < 3; ch = ch + 1) begin: g_snap_dma
			assign snap_dma_phase[ch*48 +: 48] =
				{prescaler_cnt[ch], pause_cnt[ch], loop_addr[ch], loop_cnt[ch]};
		end
	endgenerate
	// Arnold V §2.6 extends a LOAD by one 1 us cycle for an overlapping 8255
	// access, or by two when that access writes a PSG register. Keep the
	// strongest collision seen while the LOAD is busy. Exclusive ownership
	// ends after the eighth cycle, but a PSG write arriving in a ninth cycle
	// still raises the total to ten.
	reg [1:0] load_extra;
	reg       load_extension;

	// Execute only channels that fetched a word, in channel order.
	wire [4:0] exec_after0_state = active_ch[1] ? ST_EXEC1_A :
	                               active_ch[2] ? ST_EXEC2_A : ST_DONE;
	wire [4:0] exec_after1_state = active_ch[2] ? ST_EXEC2_A : ST_DONE;

	// ST_DEAD counts any final prescaler tick before the fetch phase selects
	// channels. pause_zero mirrors pause_cnt == 0 so that channel selection
	// has no 12-bit zero detect in the DMA address and compare paths.
	wire [2:0] fetch_ch = dcsr_ena & pause_zero;
	// ST_DEAD opens all three channels in fetch_open, and each selected
	// channel opens one more slot for higher-numbered channels. If no
	// eligible channel owns that slot at CCLK, execute starts there.
	wire [2:0] slot_ch = fetch_ch & fetch_open;
	wire [2:0] slot_select = slot_ch[0] ? 3'b001 :
	                         slot_ch[1] ? 3'b010 : {slot_ch[2], 2'b00};
	wire [2:0] slot_higher = {slot_select[0] | slot_select[1], slot_select[0], 1'b0};
	wire [1:0] slot_first = slot_select[0] ? 2'd0 : slot_select[1] ? 2'd1 : 2'd2;
	wire [15:0] slot_addr = {sar_cur[slot_first][15:1], 1'b0};
	// Compare each channel's address before the 3:1 channel mux, directly from
	// registers, to keep the path short.
	wire [2:0] slot_hit = {
		ram_word_addr == {sar_cur[2][15:1], 1'b0},
		ram_word_addr == {sar_cur[1][15:1], 1'b0},
		ram_word_addr == {sar_cur[0][15:1], 1'b0}
	};

	// HARDWARE VERIFIED [ASIC-DMA-SAR-WRITE]: a SAR write in C0=54 or earlier
	// redirects this line's fetch, and from C0=55 the old word runs first.
	// MODEL LIMIT [ASIC-DMA-SAR-WRITE]: the address stays open until the CCLK
	// after the slot, and the point inside that clock where silicon stops
	// accepting writes is inferred.
	wire [2:0] sar_write = {sar2_wr, sar1_wr, sar0_wr};
	reg  [2:0] sar_write_q;
	wire [2:0] sar_store = sar_write_q & ~sar_write;
	wire [2:0] exec_now = (cclk_en_p && !(|slot_select)) ? {
		state == ST_EXEC2_A,
		state == ST_EXEC1_A,
		state == ST_EXEC0_A
	} : 3'b000;
	wire [15:0] sar_data [0:2];
	assign sar_data[0] = {sar0_hi, sar0_lo};
	assign sar_data[1] = {sar1_hi, sar1_lo};
	assign sar_data[2] = {sar2_hi, sar2_lo};

	reg  [2:0] sar_window;
	wire [2:0] sar_prefetch_ch = sar_write & (sar_window | slot_select);
	wire [1:0] sar_prefetch_first = sar_prefetch_ch[0] ? 2'd0 :
	                                sar_prefetch_ch[1] ? 2'd1 : 2'd2;
	reg  [2:0] sar_prefetch_q;
	wire [2:0] sar_prefetch_sel_q = sar_prefetch_q[0] ? 3'b001 :
	                                sar_prefetch_q[1] ? 3'b010 : {sar_prefetch_q[2], 2'b00};
	reg  [15:0] sar_prefetch_addr;
	reg  [15:0] sar_prefetch_word;
	reg  sar_prefetch_valid;
	wire [2:0] sar_prefetch_addr_eq = {
		sar_prefetch_addr == {sar_data[2][15:1], 1'b0},
		sar_prefetch_addr == {sar_data[1][15:1], 1'b0},
		sar_prefetch_addr == {sar_data[0][15:1], 1'b0}
	};
	wire sar_prefetch_same_addr = |(sar_prefetch_sel_q & sar_prefetch_addr_eq);

	// The CCLK that closes a fetch fixes its channel and address. If RAM has
	// not returned the word by then, it stays pending and is latched on the
	// first clock it is ready. The CCLK cadence never waits. Pending words are
	// served in channel order, one RAM request at a time.
	reg  [2:0]  pend;
	reg  [15:0] pend_addr [0:2];
	// LOAD drives the register address at ST_EXEC*_A and the data at
	// ST_EXEC*_C. Sample the data byte when execute starts, so that a later
	// RAM return cannot pair the old register with a new byte.
	reg  [7:0] load_byte;
	wire [2:0]  pend_sel = pend[0] ? 3'b001 : pend[1] ? 3'b010 : {pend[2], 2'b00};
	wire [1:0]  pend_ch = pend[0] ? 2'd0 : pend[1] ? 2'd1 : 2'd2;
	wire [2:0]  pend_hit = {
		ram_word_addr == pend_addr[2],
		ram_word_addr == pend_addr[1],
		ram_word_addr == pend_addr[0]
	};

	// Constant channel and state arguments keep the three register banks
	// independent when synthesis inlines each execute_word call.
	task execute_word;
		input [1:0] channel;
		input [4:0] load_state;
		input [4:0] after_state;
		begin
			if (!active_ch[channel]) begin
				state <= after_state;
			end
			else begin
				// Bit 15 is unused. Bits 14:12 select independent operations
				// (Extra CPC Plus Hardware Information, DMA opcode table).
				if (instr[channel][14:12] == 3'b000) begin // LOAD (8 cycles)
					// Substep 0: Acquire ownership, set target PSG register address
					dma_load_owner <= 1'b1;
					dma_load_busy  <= 1'b1;
					load_extra     <= cpu_psg_write ? 2'd2 :
					                  cpu_ppi_access ? 2'd1 : 2'd0;
					load_extension <= 1'b0;
					psg_active     <= 1'b1;
					psg_bdir       <= 1'b1;
					psg_bc1        <= 1'b1;
					load_byte      <= instr[channel][7:0];
					psg_dout       <= {4'h0, instr[channel][11:8]};
					state          <= load_state;
				end
				else begin
					if (instr[channel][12] && ((instr[channel][11:0] != 12'd0) || instr[channel][13])) begin
						pause_cnt[channel] <= instr[channel][11:0];
						pause_zero[channel] <= (instr[channel][11:0] == 12'd0);
						pause_load_ppr[channel] <= 1'b1;
					end
					// LOOP is tested before REPEAT reloads the count
					// [ASIC-DMA-REPEAT].
					if (instr[channel][14]) begin
						if (instr[channel][5]) dcsr_ena_clr[channel] <= 1'b1;
						if (instr[channel][4]) dma_int_set[channel] <= 1'b1;
						// STOP suppresses LOOP (Quasar, "L'ASIC: 1 + 1 = ?").
						if (instr[channel][0] && !instr[channel][5] &&
						    (loop_cnt[channel] != 12'd0)) begin
							sar_cur[channel] <= loop_addr[channel];
							loop_cnt[channel] <= loop_cnt[channel] - 12'd1;
						end
					end
					if (instr[channel][13]) begin
						loop_cnt[channel] <= repeat_branches(instr[channel][11:0]);
						loop_addr[channel] <= sar_cur[channel];
					end
					state <= after_state;
				end
			end
		end
	endtask

	// LOAD phases B through G drive {BDIR, BC1}. Inactive phases
	// separate the data write and CPU address restore and hold the bus.
	localparam [1:0] PSG_INACTIVE = 2'b00, PSG_WRITE = 2'b10, PSG_RESTORE = 2'b11;

	task load_step;
		input [4:0] next_state;
		input [1:0] command;
		begin
			if (cpu_psg_write) load_extra <= 2'd2;
			else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
			{psg_bdir, psg_bc1} <= command;
			if (command == PSG_WRITE) psg_dout <= load_byte;
			if (command == PSG_RESTORE) psg_dout <= cpu_psg_addr;
			state <= next_state;
		end
	endtask

	task finish_load;
		input [4:0] after_state;
		begin
			// Exclusive PPI/PSG ownership ends with the eighth cycle. Arnold V
			// caps the CPU wait at 8 us even though a LOAD stays busy for its
			// extra one or two cycles.
			if (!load_extension) begin
				dma_load_owner <= 1'b0;
				psg_active     <= 1'b0;
				psg_bdir       <= 1'b0;
				psg_bc1        <= 1'b0;
				load_extension <= 1'b1;
				if (cpu_psg_write) load_extra <= 2'd2;
				else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
				if (!cpu_ppi_access && (load_extra == 2'd0)) begin
					dma_load_busy <= 1'b0;
					state <= after_state;
				end
			end
			else if (load_extra > 2'd1) begin
				// One of the two extra cycles remains. Zero marks it, so a
				// held PSG level is not counted a second time.
				load_extra <= 2'd0;
			end
			else if (cpu_psg_write && (load_extra == 2'd1)) begin
				// Take the late upgrade now, so a held CPU level cannot extend
				// the LOAD beyond two extra cycles.
				load_extra <= 2'd0;
			end
			else begin
				load_extra <= 2'd0;
				dma_load_busy <= 1'b0;
				state <= after_state;
			end
		end
	endtask

	integer c;

	always @(posedge clk) begin
		if (reset) begin
			hsync_d        <= 1'b0;
			state          <= ST_IDLE;
			active_ch      <= 3'd0;
			fetch_open     <= 3'd0;
			sar_write_q    <= 3'd0;
			sar_window     <= 3'd0;
			sar_prefetch_q <= 3'd0;
			sar_prefetch_valid <= 1'b0;
			pause_load_ppr <= 3'd0;
			pause_zero     <= 3'b111;
			dcsr_ena_clr   <= 3'd0;
			dma_int_set    <= 3'd0;
			ram_req        <= 1'b0;
			ram_addr       <= 16'd0;
			pend           <= 3'd0;
			dma_load_owner <= 1'b0;
			dma_load_busy  <= 1'b0;
			load_extra     <= 2'd0;
			load_extension <= 1'b0;
			psg_bdir       <= 1'b0;
			psg_bc1        <= 1'b0;
			psg_dout       <= 8'd0;
			psg_active     <= 1'b0;
			load_byte      <= 8'd0;

			for (c = 0; c < 3; c = c + 1) begin
				sar_cur[c]       <= 16'd0;
				pause_cnt[c]     <= 12'd0;
				prescaler_cnt[c] <= 8'd0;
				loop_cnt[c]      <= 12'd0;
				loop_addr[c]     <= 16'd0;
				instr[c]         <= 16'd0;
			end
		end
		else if (sna_load) begin
			// Snapshot restore: drop every transfer in flight and load the
			// serialised fields. The live SARs come from the settled register
			// file, with no CPU write strobe replayed. The pause field is the
			// remaining tick count and the prescaler field its remaining
			// phase. hsync_d takes the restored HSYNC level, so an active
			// HSYNC is not a new line edge.
			hsync_d        <= sna_hsync;
			state          <= ST_IDLE;
			active_ch      <= 3'd0;
			fetch_open     <= 3'd0;
			sar_write_q    <= 3'd0;
			sar_window     <= 3'd0;
			sar_prefetch_q <= 3'd0;
			sar_prefetch_valid <= 1'b0;
			pause_load_ppr <= 3'd0;
			dcsr_ena_clr   <= 3'd0;
			dma_int_set    <= 3'd0;
			ram_req        <= 1'b0;
			ram_addr       <= 16'd0;
			pend           <= 3'd0;
			dma_load_owner <= 1'b0;
			dma_load_busy  <= 1'b0;
			load_extra     <= 2'd0;
			load_extension <= 1'b0;
			psg_bdir       <= 1'b0;
			psg_bc1        <= 1'b0;
			psg_dout       <= 8'd0;
			psg_active     <= 1'b0;
			load_byte      <= 8'd0;

			sar_cur[0]       <= {sar0_hi, sar0_lo};
			sar_cur[1]       <= {sar1_hi, sar1_lo};
			sar_cur[2]       <= {sar2_hi, sar2_lo};
			pause_cnt[0]     <= sna_pause_cnt0;
			pause_cnt[1]     <= sna_pause_cnt1;
			pause_cnt[2]     <= sna_pause_cnt2;
			pause_zero       <= {sna_pause_cnt2 == 12'd0,
			                     sna_pause_cnt1 == 12'd0,
			                     sna_pause_cnt0 == 12'd0};
			prescaler_cnt[0] <= sna_pause_presc0;
			prescaler_cnt[1] <= sna_pause_presc1;
			prescaler_cnt[2] <= sna_pause_presc2;
			loop_cnt[0]      <= sna_loop_cnt0;
			loop_cnt[1]      <= sna_loop_cnt1;
			loop_cnt[2]      <= sna_loop_cnt2;
			loop_addr[0]     <= sna_loop_addr0;
			loop_addr[1]     <= sna_loop_addr1;
			loop_addr[2]     <= sna_loop_addr2;
			instr[0]         <= 16'd0;
			instr[1]         <= 16'd0;
			instr[2]         <= 16'd0;
		end
		else begin
			hsync_d <= hsync;
			dcsr_ena_clr <= 3'd0;
			dma_int_set  <= 3'd0;

			// RAM request: the oldest pending word, else a redirected fetch,
			// else the current slot. A rising HSYNC ends the line, so a word
			// still outstanding is dropped instead of landing in the next
			// line's instr. ram_ready, ram_word_addr and ram_data are one
			// sample; ram_addr is only the live request.
			// The replacement word of a SAR write is read while the CPU still
			// holds /WR. Its own latch keeps the original instruction usable
			// until the write ends and commits.
			sar_write_q <= sar_write;
			sar_prefetch_q <= hsync_rising ? 3'd0 : sar_prefetch_ch;
			sar_prefetch_addr <= {sar_data[sar_prefetch_first][15:1], 1'b0};
			if (hsync_rising || sar_prefetch_q != sar_prefetch_ch ||
			    !sar_prefetch_same_addr)
				sar_prefetch_valid <= 1'b0;
			else if (|sar_prefetch_q && ram_ready && ram_word_addr == sar_prefetch_addr) begin
				sar_prefetch_valid <= 1'b1;
				sar_prefetch_word <= ram_data;
			end

			for (c = 0; c < 3; c = c + 1) begin
				if (!hsync_rising && pend_sel[c] && ram_ready && pend_hit[c]) begin
					instr[c] <= ram_data;
					pend[c]  <= 1'b0;
				end
			end

			// Keep the oldest outstanding channel ahead of speculative
			// reads for later channels.
			if (|pend && !hsync_rising && !(|(pend_sel & sar_prefetch_q))) begin
				ram_req  <= 1'b1;
				ram_addr <= pend_addr[pend_ch];
			end
			else if (|sar_prefetch_q && !hsync_rising) begin
				ram_req  <= 1'b1;
				ram_addr <= sar_prefetch_addr;
			end
			else if (|fetch_open) begin
				ram_req  <= |slot_ch;
				ram_addr <= slot_addr;
			end
			else
				ram_req <= 1'b0;

			// HARDWARE VERIFIED [ASIC-DMA-PPR-LAUNCH]: the first interval of a
			// PAUSE uses a PPR written in C0=55 or earlier, and a write in
			// C0=56 misses it.
			// MODEL LIMIT [ASIC-DMA-PPR-LAUNCH]: loading PPR one CCLK after
			// the PAUSE executes is inferred.
			if (cclk_en_p)
				pause_load_ppr <= 3'd0;

			// HARDWARE VERIFIED [ASIC-DMA-PPR-LIVE]: a PPR write ends the
			// current prescaler interval, on this line for writes in C0=50..52
			// and on the next line from C0=53, even when the value is
			// unchanged.
			// MODEL LIMIT [ASIC-DMA-PPR-LIVE]: ticking at the CCLK that closes
			// the dead cycle is inferred.
			for (c = 0; c < 3; c = c + 1) begin
				if (pause_load_ppr[c]) begin
					if (cclk_en_p) prescaler_cnt[c] <= ppr_value[c];
				end
				else if (dcsr_ena[c] && !pause_zero[c]) begin
					if (!hsync_rising && cclk_en_p && state == ST_DEAD) begin
						if ((prescaler_cnt[c] == 8'd0) || ppr_wr[c]) begin
							prescaler_cnt[c] <= ppr_value[c];
							pause_cnt[c]     <= pause_cnt[c] - 12'd1;
							pause_zero[c]    <= (pause_cnt[c] == 12'd1);
						end
						else
							prescaler_cnt[c] <= prescaler_cnt[c] - 8'd1;
					end
					else if (ppr_wr[c])
						prescaler_cnt[c] <= 8'd0;
				end
			end

			// The closing CCLK commits exactly one selected channel's word.
			for (c = 0; c < 3; c = c + 1) begin
				if (!hsync_rising && cclk_en_p && slot_select[c]) begin
					if (ram_ready && !(|pend) && slot_hit[c])
						instr[c] <= ram_data;
					else begin
						pend[c]      <= 1'b1;
						pend_addr[c] <= {sar_cur[c][15:1], 1'b0};
					end
					sar_cur[c] <= sar_cur[c] + 16'd2;
				end
			end

			if (hsync_rising)
				sar_window <= 3'd0;
			else if (cclk_en_p)
				sar_window <= slot_select;

			for (c = 0; c < 3; c = c + 1) begin
				if (sar_store[c]) begin
					if (!hsync_rising && ((sar_window[c] && !exec_now[c]) || (cclk_en_p && slot_select[c]))) begin
						sar_cur[c] <= sar_data[c] + 16'd2;
						if (sar_prefetch_q[c] && sar_prefetch_valid) begin
							instr[c] <= sar_prefetch_word;
							pend[c] <= 1'b0;
						end
						else if (ram_ready && ram_word_addr == {sar_data[c][15:1], 1'b0}) begin
							instr[c] <= ram_data;
							pend[c] <= 1'b0;
						end
						else begin
							pend[c] <= 1'b1;
							pend_addr[c] <= {sar_data[c][15:1], 1'b0};
						end
					end
					else
						sar_cur[c] <= sar_data[c];
				end
			end

			if (hsync_rising) begin
				pend <= 3'd0;
				active_ch <= 3'd0;
				fetch_open <= 3'd0;
				// Capture the raw edge even between CCLK enables. Arnold V
				// §2.6 gives one dead 1 us cycle before the fetch phase.
				state <= ST_WAIT_CCLK;
			end
			else begin
				if (cclk_en_p) begin
				fetch_open <= slot_higher;
				if (|slot_select) begin
					active_ch <= active_ch | slot_select;
					if (state == ST_FETCH_FIRST)
						state <= slot_select[0] ? ST_EXEC0_A :
						         slot_select[1] ? ST_EXEC1_A : ST_EXEC2_A;
				end
				else case (state)
				ST_IDLE: begin
					dma_load_owner <= 1'b0;
					dma_load_busy  <= 1'b0;
					psg_active     <= 1'b0;
					psg_bdir       <= 1'b0;
					psg_bc1        <= 1'b0;
				end

				ST_WAIT_CCLK: begin
					state <= ST_DEAD;
				end

				// Arnold V §2.6: one dead 1 us cycle after HSYNC, then one
				// fetch cycle per active channel, in channel order.
				ST_DEAD: begin
					fetch_open <= 3'b111;
					state <= ST_FETCH_FIRST;
				end

				// HARDWARE VERIFIED [ASIC-DMA-ENABLE]: a DCSR enable written
				// in C0=53 or earlier starts its channel on this line, one
				// written in C0=54 on the next line, and a running lower
				// channel leaves one more slot for a higher one.
				// MODEL LIMIT [ASIC-DMA-ENABLE]: sampling the enables at the
				// CCLK that closes each fetch slot is inferred.
				//
				// A late selection leaves the word pending (see pend). The
				// word is due by tick 72+8k of its fetch cycle, where k counts
				// the 8-tick slots taken by a higher-priority SDRAM client
				// (CPU, cartridge, due refresh or tape). For k=3 that is tick
				// 96. The motherboard registers it, so it arrives here at tick
				// 97. The fetch closes at tick 64 and execute starts at tick
				// 128, which leaves 31 ticks.
				// A late SAR redirect can leave only two usable SDRAM slots
				// before execute. Tape reads cannot take consecutive slots,
				// and Amstrad.sv keeps normal CPU timing while the tape coasts
				// so that a CPU fetch cannot take the other one (sim/plus
				// d5-tape-dma).
				ST_FETCH_FIRST: state <= ST_IDLE;

				ST_EXEC0_A: execute_word(2'd0, ST_EXEC0_B, exec_after0_state);
				ST_EXEC0_B: load_step(ST_EXEC0_C, PSG_INACTIVE);
				ST_EXEC0_C: load_step(ST_EXEC0_D, PSG_WRITE);
				ST_EXEC0_D: load_step(ST_EXEC0_E, PSG_INACTIVE);
				ST_EXEC0_E: load_step(ST_EXEC0_F, PSG_RESTORE);
				ST_EXEC0_F: load_step(ST_EXEC0_G, PSG_INACTIVE);
				ST_EXEC0_G: load_step(ST_EXEC0_H, PSG_INACTIVE);
				ST_EXEC0_H: finish_load(exec_after0_state);

				ST_EXEC1_A: execute_word(2'd1, ST_EXEC1_B, exec_after1_state);
				ST_EXEC1_B: load_step(ST_EXEC1_C, PSG_INACTIVE);
				ST_EXEC1_C: load_step(ST_EXEC1_D, PSG_WRITE);
				ST_EXEC1_D: load_step(ST_EXEC1_E, PSG_INACTIVE);
				ST_EXEC1_E: load_step(ST_EXEC1_F, PSG_RESTORE);
				ST_EXEC1_F: load_step(ST_EXEC1_G, PSG_INACTIVE);
				ST_EXEC1_G: load_step(ST_EXEC1_H, PSG_INACTIVE);
				ST_EXEC1_H: finish_load(exec_after1_state);

				ST_EXEC2_A: execute_word(2'd2, ST_EXEC2_B, ST_DONE);
				ST_EXEC2_B: load_step(ST_EXEC2_C, PSG_INACTIVE);
				ST_EXEC2_C: load_step(ST_EXEC2_D, PSG_WRITE);
				ST_EXEC2_D: load_step(ST_EXEC2_E, PSG_INACTIVE);
				ST_EXEC2_E: load_step(ST_EXEC2_F, PSG_RESTORE);
				ST_EXEC2_F: load_step(ST_EXEC2_G, PSG_INACTIVE);
				ST_EXEC2_G: load_step(ST_EXEC2_H, PSG_INACTIVE);
				ST_EXEC2_H: finish_load(ST_DONE);

				ST_DONE: begin
					dma_load_owner <= 1'b0;
					dma_load_busy  <= 1'b0;
					psg_active     <= 1'b0;
					psg_bdir       <= 1'b0;
					psg_bc1        <= 1'b0;
					state          <= ST_IDLE;
				end

				default: state <= ST_IDLE;
				endcase
				end
			end
		end
	end

	// HARDWARE VERIFIED [ASIC-DMA-EXEC-FLAG]: DCSR bit 3 reads 1 in the 1 us
	// after each executed instruction, and for the eight execute cycles of a
	// LOAD.
	// MODEL LIMIT [ASIC-DMA-EXEC-FLAG]: the edges inside that microsecond and
	// the flag during an extended LOAD are inferred.
	wire exec_first = (state == ST_EXEC0_A && active_ch[0]) ||
	                  (state == ST_EXEC1_A && active_ch[1]) ||
	                  (state == ST_EXEC2_A && active_ch[2]);
	wire exec_load = (state >= ST_EXEC0_B && state <= ST_EXEC0_H) ||
	                 (state >= ST_EXEC1_B && state <= ST_EXEC1_H) ||
	                 (state >= ST_EXEC2_B && state <= ST_EXEC2_H);
	always @(posedge clk) begin
		if (reset || sna_load)
			dma_exec <= 1'b0;
		else if (cclk_en_p)
			dma_exec <= !hsync_rising && !(|slot_select) && (exec_first || exec_load);
	end

endmodule
