// Amstrad Plus / GX4000 3-Channel DMA Sound Engine (Phase P7)
//
// Author: Gemini (Claude / Codex independent cross-provider review)
// Target: MiSTer FPGA (Quartus 17.0.2 target, DE10-Nano)
//
// Sources & Reference:
// - published ASIC references §9 (DMA Sound Engine)
// - Arnold V specification §2.6 (Automatic feeding of sound generator)
// - Arnold V specification §2.7 (Interrupt Service)
//
// Attribution:
// Portions implementing documented Amstrad Plus ASIC behaviour follow
// the Amstrad Plus / Arnold V specifications.

module asic_dma (
	input  wire        clk,            // Master 64 MHz clock
	input  wire        reset,          // Synchronous active-high reset
	input  wire        cclk_en_p,      // 4 MHz CRTC clock enable (rising phase / 1us)
	/* verilator lint_off UNUSEDSIGNAL */
	input  wire        cclk_en_n,      // 4 MHz CRTC clock enable (falling phase)
	/* verilator lint_on UNUSEDSIGNAL */

	// Timing synchronization
	input  wire        hsync,          // CRTC HSYNC (active high)

	// B8-5 slice A: snapshot apply. sna_load consumes one apply
	// transaction: live SARs reload from the settled register-file
	// outputs (not replayed CPU SAR writes), loop/pause/prescaler fields
	// restore from the settled CPC+ internal-register shadows, pending
	// FSM/instruction/RAM/LOAD/PSG transactions reset, and the HSYNC
	// edge history seeds from the settled header payload so restoring an
	// active HSYNC cannot fabricate a line edge on the next clock.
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
	input  wire        ppr0_wr,        // B20-1 CPU wrote to PPR0 (live truncation event)

	input  wire [7:0]  sar1_lo,
	input  wire [7:0]  sar1_hi,
	input  wire [7:0]  ppr1,
	input  wire        sar1_wr,        // CPU SAR1 write strobe level
	input  wire        ppr1_wr,        // B20-1 CPU wrote to PPR1

	input  wire [7:0]  sar2_lo,
	input  wire [7:0]  sar2_hi,
	input  wire [7:0]  ppr2,
	input  wire        sar2_wr,        // CPU SAR2 write strobe level
	input  wire        ppr2_wr,        // B20-1 CPU wrote to PPR2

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

	// HARDWARE VERIFIED: original CPC 6128 Plus, B20REPEAT (2026-12-06,
	// local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4398)
	// and Plus Probe Batch P8/9 DMA0 (2026-12-07, local/captures/plus-probe-20261207-hardware/IMG_4425.HEIC).
	// P8/9 confirms DMA0 REPEAT N=0..4 -> LN=1,1,3,5,7 (N-1 backward branches)
	// and excludes the old reserved no-op and REPEAT-first order on CMB1..3.
	// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-08, Open-items Probe
	// P6/6 (IMG_4440.HEIC under local/captures/plus-openitems-20261208-hardware/). After a taken REPEAT 9|LOOP
	// (6009) the CPU redirects SAR to LOOP, STOP; the LOOP branches back to
	// INT+STOP on every channel (LN=0002, DCSR C0/A0/90, DF=00 over four
	// repetitions), so the taken combined word leaves a nonzero count and
	// the next-word address as the loop context, rather than clearing the
	// count (80) or keeping the old address (FFFF). Control rows confirm a
	// SAR rewrite keeps the loop state. Section B replays P8/9 BASE, REP3,
	// CMB1, CMB2 on channels 0, 1 and 2 with identical counts
	// (0000 0005 0004 0003).
	// MODEL LIMIT: the branch lands on INT+STOP, so P6 cannot tell a
	// remaining count of 8 (the NBA reload below) from any other nonzero
	// count; counting repeated branches after the redirect would.
	// Keep loop_cnt in remaining backward branches, also its SNA format.
	// Regressions: sim/plus b20-dma-hardware, sim/plus plus-batch-hardware,
	// sim/plus plus-openitems-hardware (P6), sim/plus run/asic_dma_tests (d22).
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
	// A rising HSYNC already owns this edge, even before the FSM advances.
	// A word still pending is an open fetch: the line is not idle.
	assign snap_dma_idle = (state == ST_IDLE) && !hsync_rising && !(|pend);
	genvar ch;
	generate
		for (ch = 0; ch < 3; ch = ch + 1) begin: g_snap_dma
			assign snap_dma_phase[ch*48 +: 48] =
				{prescaler_cnt[ch], pause_cnt[ch], loop_addr[ch], loop_cnt[ch]};
		end
	endgenerate
	// Arnold V §2.6 extends a LOAD by one 1us cycle for an overlapping
	// 8255 access, or by two cycles when that access is a PSG register write.
	// Capture the strongest collision while the LOAD remains busy. Exclusive
	// ownership ends after the ordinary eighth cycle, but a PSG write arriving
	// in a PPI-created ninth cycle still upgrades the bounded total to ten.
	reg [1:0] load_extra;
	reg       load_extension;

	// Execute only channels that fetched a word, in channel order.
	wire [4:0] exec_after0_state = active_ch[1] ? ST_EXEC1_A :
	                               active_ch[2] ? ST_EXEC2_A : ST_DONE;
	wire [4:0] exec_after1_state = active_ch[2] ? ST_EXEC2_A : ST_DONE;

	// The dead cycle has already counted any terminal prescaled tick
	// by the time the fetch phase selects the channels for this line.
	// pause_zero shadows pause_cnt[c] == 0 so channel selection never
	// runs a 12-bit zero-detect into the DMA address or compare paths.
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
	// Compare each channel's address against ram_word_addr directly from
	// registers instead of after a 3:1 channel mux.
	wire [2:0] slot_hit = {
		ram_word_addr == {sar_cur[2][15:1], 1'b0},
		ram_word_addr == {sar_cur[1][15:1], 1'b0},
		ram_word_addr == {sar_cur[0][15:1], 1'b0}
	};

	// HARDWARE VERIFIED: original CPC 6128 Plus, PA10 page 1 (2026-12-06,
	// local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4392).
	// SAR writes through C54 redirect the first fetch (41 00 on L0/L1).
	// From C55 the old word runs first (01 41). The IX C54 write gives
	// exactly one execution of the replacement word, just like NN and HL.
	// Regression: sim/plus pa10-dma-phase.
	// MODEL LIMIT (B26): the slot qualifies the channel first and keeps
	// its address open until the following CCLK. Where within that clock
	// silicon stops accepting writes is unmeasured.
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

	// A fetch's closing CCLK fixes its channel and word address. When RAM has
	// not yet returned that word (the channel was selected late in the cycle,
	// or the SDRAM video port was busy), the word stays pending and is
	// latched on the first clock it is ready. CCLK-level cadence never waits.
	// Pending words are served in channel order, one RAM request at a time.
	reg  [2:0]  pend;
	reg  [15:0] pend_addr [0:2];
	// LOAD uses the register address at ST_EXEC*_A and the data byte at
	// ST_EXEC*_C. Sample the data byte when execute starts so a later
	// return cannot pair the old register with the new byte. The address
	// is already driven from instr on that same edge.
	reg  [7:0] load_byte;
	wire [2:0]  pend_sel = pend[0] ? 3'b001 : pend[1] ? 3'b010 : {pend[2], 2'b00};
	wire [1:0]  pend_ch = pend[0] ? 2'd0 : pend[1] ? 2'd1 : 2'd2;
	wire [2:0]  pend_hit = {
		ram_word_addr == pend_addr[2],
		ram_word_addr == pend_addr[1],
		ram_word_addr == pend_addr[0]
	};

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
			// One snapshot apply transaction: discard every unspecified
			// pending transfer (line FSM, latched instructions, RAM
			// request, LOAD ownership/busy, PSG drive) while restoring
			// every serialized field. Live SARs reload from the settled
			// register-file outputs — the drain already wrote them, and
			// no CPU SAR strobe is replayed. The pause field is the
			// remaining prescaled tick count and the prescaler field its
			// remaining phase, restored directly, never reset. hsync_d
			// seeds from the settled header HSYNC so an apply edge that
			// restores HSYNC=1 cannot look like a new line edge; the
			// FSM parks in IDLE so the seeded level triggers nothing.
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

			// RAM request: the oldest pending word, else the current fetch.
			// The first fetch follows live enables (see ST_FETCH_FIRST).
			// A rising HSYNC ends the line, so a word that is still out
			// is dropped instead of landing in the next line's instr.
			// ram_ready, ram_word_addr and ram_data are one sample.
			// ram_addr is only the live request.
			// Start reading the potential replacement while the CPU still
			// holds /WR. A separate word latch keeps the original fetched
			// instruction available until the write ends and commits.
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

			// HARDWARE VERIFIED: original CPC 6128 Plus, PA10 page 2 LAUNCH,
			// local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4393.
			// The first interval uses a PPR write through C55 (LN=0010);
			// C56 leaves the old first interval (LN=0009), for NN, HL and IX.
			// Regression: sim/plus pa10-dma-phase.
			// MODEL LIMIT (B26): load PPR one CCLK after the PAUSE operation.
			// The exact instant between C55 and C56 writes is unmeasured.
			if (cclk_en_p)
				pause_load_ppr <= 3'd0;

			// HARDWARE VERIFIED: original CPC 6128 Plus, PA10 page 2 LIVE,
			// local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4393.
			// C50–C52 writes advance a live pause on this line (LN=0000),
			// C53 onward on the next (LN=0001), for NN, HL and IX.
			// B20PPR (IMG_4395) also advances a same-value PPR0 rewrite.
			// Regression: sim/plus pa10-dma-phase, b20-dma-hardware.
			// MODEL LIMIT (B26): use the dead cycle's closing CCLK for the
			// iteration tick. The sub-character edge is unmeasured.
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
				// §2.6 gives one dead 1us cycle before the fetch phase.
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

				// Arnold V §2.6: one dead 1 µs cycle after HSYNC, then one
				// fetch cycle per active channel, in channel order.
				ST_DEAD: begin
					fetch_open <= 3'b111;
					state <= ST_FETCH_FIRST;
				end

				// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-05, R0=63
				// R2=51 R3=&8C, eight identical repetitions per row.
				// PA8 page 1 (IMG_4389): a DCSR enable written by LD (&6C0F),A
				// at C50..C53 starts its lists on the current line and one
				// written at C54 on the next. Steady enables give DMA1 or DMA2
				// +3 µs and both channels +4 µs after the PRI=10 reference, and
				// PAUSE 1 adds exactly one line (+68 µs). PA8 page 2 (IMG_4390)
				// covers the IC116 acknowledge split (Amstrad_motherboard.v).
				// PA9 page 1 (IMG_4391): LD (HL),A and LD (IX+0),n move the
				// same boundary with the write M-cycle: C53 caught, C54 not.
				// Private capture folders: local/captures/pa8-dma-aperture-probe/
				// and local/captures/pa9-write-phase-probe/, each under
				// hardware-6128plus-2026-12-05/. Regressions: sim/plus
				// pa8-dma-aperture and pa9-write-phase.
				//
				// HARDWARE VERIFIED: Original CPC 6128 Plus, PA10 page 3,
				// local/captures/hardware-session-2026-12-06/plus-6128plus/IMG_4394.
				// ADD C54 gives 32 22 (1+2) and 61 41 (0+1) on L0/L1.
				// SOLO C54 gives 04 10 or 02 20. A running lower channel
				// leaves one more slot to qualify a higher channel on this line.
				//
				// MODEL LIMIT (B26): Sample at each fetch slot's closing CCLK.
				// C53 write strobes end 11 core ticks before the first slot
				// closes. The exact silicon tick within that interval remains
				// unmeasured.

				// A late selection leaves the word pending (see pend above).
				// The word is due by tick 72+8k of its fetch cycle, where k is
				// the number of 8-tick slots taken by a higher-priority SDRAM
				// client (CPU, cartridge, a due refresh, or tape). k=3 is tick
				// 96, 32 ticks after the closing CCLK at tick 64. The
				// motherboard registers dma_ram_ready with that address and
				// data, so asic_dma sees the word at tick 97. Execute is the
				// next CCLK, 64 ticks after the fetch closes, which leaves
				// 31 ticks.
				// The arbiter still serves tape before a video/DMA miss.
				// Holding tape only through the fetch states still leaves
				// that 64-tick gap once the last fetch state ends, so that
				// window was not given priority. Tape that keeps every other
				// slot through the execute edge, against CPU, cartridge and
				// refresh, can still deliver a stale word.
				ST_FETCH_FIRST: state <= ST_IDLE;

				// Channel 0 execute
				ST_EXEC0_A: begin
					if (!active_ch[0]) begin
						state <= exec_after0_state;
					end
					else begin
						// KT Extra CPC Plus Hardware Information, DMA opcode table:
						// bit15 unused; bits14:12 select independent operations.
						if (instr[0][14:12] == 3'b000) begin // LOAD (8 cycles)
							// Substep 0: Acquire ownership, set target PSG register address
							dma_load_owner <= 1'b1;
							dma_load_busy  <= 1'b1;
							load_extra     <= cpu_psg_write ? 2'd2 :
							                  cpu_ppi_access ? 2'd1 : 2'd0;
							load_extension <= 1'b0;
							psg_active     <= 1'b1;
							psg_bdir       <= 1'b1;
							psg_bc1        <= 1'b1;
							load_byte      <= instr[0][7:0];
							psg_dout       <= {4'h0, instr[0][11:8]};
							state          <= ST_EXEC0_B;
						end
						else begin
							if (instr[0][12] && ((instr[0][11:0] != 12'd0) || instr[0][13])) begin
								pause_cnt[0] <= instr[0][11:0];
								pause_zero[0] <= (instr[0][11:0] == 12'd0);
								pause_load_ppr[0] <= 1'b1;
							end
							// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-07,
							// Plus Probe Batch P8/9 DMA0 (IMG_4425.HEIC): CMB1=0004,
							// CMB2=0003, CMB3=0000 exclude no-op and REPEAT-first order.
							// Open-items P6/6 (IMG_4440.HEIC) confirms the loop target
							// and a nonzero count after a taken combined REPEAT|LOOP;
							// the exact count from the NBA reload is MODEL LIMIT (header).
							if (instr[0][14]) begin
								if (instr[0][5]) dcsr_ena_clr[0] <= 1'b1;
								if (instr[0][4]) dma_int_set[0] <= 1'b1;
								// Quasar L'ASIC, "1 + 1 = ?": STOP suppresses LOOP.
								if (instr[0][0] && !instr[0][5] &&
								    (loop_cnt[0] != 12'd0)) begin
									sar_cur[0] <= loop_addr[0];
									loop_cnt[0] <= loop_cnt[0] - 12'd1;
								end
							end
							if (instr[0][13]) begin
								loop_cnt[0] <= repeat_branches(instr[0][11:0]);
								loop_addr[0] <= sar_cur[0];
							end
							state <= exec_after0_state;
						end
					end
				end

				ST_EXEC0_B: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					// Substep 1: Inactive separation
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC0_C;
				end

				ST_EXEC0_C: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					// Substep 2: Write data to PSG
					psg_bdir <= 1'b1;
					psg_bc1  <= 1'b0;
					psg_dout <= load_byte;
					state    <= ST_EXEC0_D;
				end

				ST_EXEC0_D: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					// Substep 3: Inactive separation
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC0_E;
				end

				ST_EXEC0_E: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					// Substep 4: Restore CPU-selected PSG register address
					psg_bdir <= 1'b1;
					psg_bc1  <= 1'b1;
					psg_dout <= cpu_psg_addr;
					state    <= ST_EXEC0_F;
				end

				ST_EXEC0_F: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					// Substep 5: Inactive separation
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC0_G;
				end

				ST_EXEC0_G: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					// Substep 6: Hold / collision margin
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC0_H;
				end

				ST_EXEC0_H: begin
					// The ordinary eighth cycle ends exclusive PPI/PSG
					// ownership. Arnold caps the CPU wait at 8us even
					// though LOAD remains busy for its +1/+2 cycles.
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
							state <= exec_after0_state;
						end
					end
					else if (load_extra > 2'd1) begin
						// The first +2 extension cycle leaves exactly one
						// final cycle, represented by zero to prevent a held
						// PSG level from being classified a second time.
						load_extra <= 2'd0;
					end
					else if (cpu_psg_write && (load_extra == 2'd1)) begin
						// Consume the late upgrade now so a held CPU level
						// cannot extend the LOAD beyond the documented +2.
						load_extra <= 2'd0;
					end
					else begin
						load_extra <= 2'd0;
						dma_load_busy <= 1'b0;
						state <= exec_after0_state;
					end
				end

				// Channel 1 execute
				ST_EXEC1_A: begin
					if (!active_ch[1]) begin
						state <= exec_after1_state;
					end
					else begin
						// KT Extra CPC Plus Hardware Information, DMA opcode table:
						// bit15 unused; bits14:12 select independent operations.
						if (instr[1][14:12] == 3'b000) begin // LOAD (8 cycles)
							dma_load_owner <= 1'b1;
							dma_load_busy  <= 1'b1;
							load_extra     <= cpu_psg_write ? 2'd2 :
							                  cpu_ppi_access ? 2'd1 : 2'd0;
							load_extension <= 1'b0;
							psg_active     <= 1'b1;
							psg_bdir       <= 1'b1;
							psg_bc1        <= 1'b1;
							load_byte      <= instr[1][7:0];
							psg_dout       <= {4'h0, instr[1][11:8]};
							state          <= ST_EXEC1_B;
						end
						else begin
							if (instr[1][12] && ((instr[1][11:0] != 12'd0) || instr[1][13])) begin
								pause_cnt[1] <= instr[1][11:0];
								pause_zero[1] <= (instr[1][11:0] == 12'd0);
								pause_load_ppr[1] <= 1'b1;
							end
							// HARDWARE VERIFIED (P8/9 CMB1..3; Open-items P6/6 target and
							// nonzero count on channels 1 and 2): LOOP-before-REPEAT
							// NBA reload on channel 1; exact count is MODEL LIMIT.
							if (instr[1][14]) begin
								if (instr[1][5]) dcsr_ena_clr[1] <= 1'b1;
								if (instr[1][4]) dma_int_set[1] <= 1'b1;
								// Quasar L'ASIC, "1 + 1 = ?": STOP suppresses LOOP.
								if (instr[1][0] && !instr[1][5] &&
								    (loop_cnt[1] != 12'd0)) begin
									sar_cur[1] <= loop_addr[1];
									loop_cnt[1] <= loop_cnt[1] - 12'd1;
								end
							end
							if (instr[1][13]) begin
								loop_cnt[1] <= repeat_branches(instr[1][11:0]);
								loop_addr[1] <= sar_cur[1];
							end
							state <= exec_after1_state;
						end
					end
				end

				ST_EXEC1_B: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC1_C;
				end

				ST_EXEC1_C: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b1;
					psg_bc1  <= 1'b0;
					psg_dout <= load_byte;
					state    <= ST_EXEC1_D;
				end

				ST_EXEC1_D: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC1_E;
				end

				ST_EXEC1_E: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b1;
					psg_bc1  <= 1'b1;
					psg_dout <= cpu_psg_addr;
					state    <= ST_EXEC1_F;
				end

				ST_EXEC1_F: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC1_G;
				end

				ST_EXEC1_G: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC1_H;
				end

				ST_EXEC1_H: begin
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
							state <= exec_after1_state;
						end
					end
					else if (load_extra > 2'd1) begin
						load_extra <= 2'd0;
					end
					else if (cpu_psg_write && (load_extra == 2'd1)) begin
						load_extra <= 2'd0;
					end
					else begin
						load_extra <= 2'd0;
						dma_load_busy <= 1'b0;
						state <= exec_after1_state;
					end
				end

				// Channel 2 execute
				ST_EXEC2_A: begin
					if (!active_ch[2]) begin
						state <= ST_DONE;
					end
					else begin
						// KT Extra CPC Plus Hardware Information, DMA opcode table:
						// bit15 unused; bits14:12 select independent operations.
						if (instr[2][14:12] == 3'b000) begin // LOAD (8 cycles)
							dma_load_owner <= 1'b1;
							dma_load_busy  <= 1'b1;
							load_extra     <= cpu_psg_write ? 2'd2 :
							                  cpu_ppi_access ? 2'd1 : 2'd0;
							load_extension <= 1'b0;
							psg_active     <= 1'b1;
							psg_bdir       <= 1'b1;
							psg_bc1        <= 1'b1;
							load_byte      <= instr[2][7:0];
							psg_dout       <= {4'h0, instr[2][11:8]};
							state          <= ST_EXEC2_B;
						end
						else begin
							if (instr[2][12] && ((instr[2][11:0] != 12'd0) || instr[2][13])) begin
								pause_cnt[2] <= instr[2][11:0];
								pause_zero[2] <= (instr[2][11:0] == 12'd0);
								pause_load_ppr[2] <= 1'b1;
							end
							// HARDWARE VERIFIED (P8/9 CMB1..3; Open-items P6/6 target and
							// nonzero count on channels 1 and 2): LOOP-before-REPEAT
							// NBA reload on channel 2; exact count is MODEL LIMIT.
							if (instr[2][14]) begin
								if (instr[2][5]) dcsr_ena_clr[2] <= 1'b1;
								if (instr[2][4]) dma_int_set[2] <= 1'b1;
								// Quasar L'ASIC, "1 + 1 = ?": STOP suppresses LOOP.
								if (instr[2][0] && !instr[2][5] &&
								    (loop_cnt[2] != 12'd0)) begin
									sar_cur[2] <= loop_addr[2];
									loop_cnt[2] <= loop_cnt[2] - 12'd1;
								end
							end
							if (instr[2][13]) begin
								loop_cnt[2] <= repeat_branches(instr[2][11:0]);
								loop_addr[2] <= sar_cur[2];
							end
							state <= ST_DONE;
						end
					end
				end

				ST_EXEC2_B: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC2_C;
				end

				ST_EXEC2_C: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b1;
					psg_bc1  <= 1'b0;
					psg_dout <= load_byte;
					state    <= ST_EXEC2_D;
				end

				ST_EXEC2_D: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC2_E;
				end

				ST_EXEC2_E: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b1;
					psg_bc1  <= 1'b1;
					psg_dout <= cpu_psg_addr;
					state    <= ST_EXEC2_F;
				end

				ST_EXEC2_F: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC2_G;
				end

				ST_EXEC2_G: begin
					if (cpu_psg_write) load_extra <= 2'd2;
					else if (cpu_ppi_access && (load_extra == 2'd0)) load_extra <= 2'd1;
					psg_bdir <= 1'b0;
					psg_bc1  <= 1'b0;
					state    <= ST_EXEC2_H;
				end

				ST_EXEC2_H: begin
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
							state <= ST_DONE;
						end
					end
					else if (load_extra > 2'd1) begin
						load_extra <= 2'd0;
					end
					else if (cpu_psg_write && (load_extra == 2'd1)) begin
						load_extra <= 2'd0;
					end
					else begin
						load_extra <= 2'd0;
						dma_load_busy <= 1'b0;
						state <= ST_DONE;
					end
				end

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

	// HARDWARE VERIFIED: original CPC 6128 Plus, 2026-12-08, Open-items Probe
	// P5/6 (IMG_4439.HEIC under local/captures/plus-openitems-20261208-hardware/). DCSR bit 3 reads 1 in the
	// 1 us bin after each executed instruction, whatever it does: INT+STOP,
	// STOP, INT, NOP, PAUSE, REPEAT and a taken LOOP all give B3=02 at
	// BINS 05-05 (two repetitions), channel 1 and 2 likewise (A8, 98), all
	// three channels give 06 at 07-09, and LOAD R0 holds it for 16 reads
	// over 05-0C, its eight execute cycles. It reads 0 outside those bins.
	// Regressions: sim/plus plus-openitems-hardware (P5),
	// sim/plus plus-followup-hardware (P3), sim/plus b20-dma-hardware (ST
	// cells exact except three listed read-phase differences).
	// MODEL LIMIT: CPU reads land at one phase of each microsecond, so the
	// edges inside the bin are unobserved. Here the flag spans the CCLK
	// period that follows each execute edge. A LOAD extended by a
	// colliding PPI access is untested; the flag follows the extension.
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
