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
	input  wire        sar0_wr,        // CPU wrote to SAR0 (reloads current address)
	input  wire        ppr0_wr,        // B20-1 CPU wrote to PPR0 (live truncation event)

	input  wire [7:0]  sar1_lo,
	input  wire [7:0]  sar1_hi,
	input  wire [7:0]  ppr1,
	input  wire        sar1_wr,        // CPU wrote to SAR1
	input  wire        ppr1_wr,        // B20-1 CPU wrote to PPR1

	input  wire [7:0]  sar2_lo,
	input  wire [7:0]  sar2_hi,
	input  wire [7:0]  ppr2,
	input  wire        sar2_wr,        // CPU wrote to SAR2
	input  wire        ppr2_wr,        // B20-1 CPU wrote to PPR2

	input  wire [2:0]  dcsr_ena,       // Channel enable bits from DCSR[2:0]

	// Feedback to asic_regs / DCSR
	output reg  [2:0]  dcsr_ena_clr,   // Pulse to clear channel enable on STOP
	output reg  [2:0]  dma_int_set,    // Pulse to set DCSR interrupt flag on INT

	// Current SAR output for status/debug
	output wire [15:0] sar0_addr,
	output wire [15:0] sar1_addr,
	output wire [15:0] sar2_addr,

	// 16-bit RAM fetch interface
	output reg         ram_req,
	output reg  [15:0] ram_addr,
	input  wire [15:0] ram_data,       // CPU interface / arbitration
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
	reg [7:0]  prescaler_cnt [0:2];
	reg [11:0] loop_cnt [0:2];
	reg [15:0] loop_addr [0:2];

	assign sar0_addr = sar_cur[0];
	assign sar1_addr = sar_cur[1];
	assign sar2_addr = sar_cur[2];

	// HSYNC edge detection
	reg hsync_d;
	wire hsync_rising = hsync && !hsync_d;

	// Active channels for current scanline
	reg [2:0] active_ch;
	reg [15:0] instr [0:2];

	// State machine definition (5-bit state encoding)
	localparam [4:0]
		ST_IDLE      = 5'd0,
		ST_DEAD      = 5'd1,
		ST_FETCH0    = 5'd2,
		ST_FETCH1    = 5'd3,
		ST_FETCH2    = 5'd4,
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
		ST_DONE      = 5'd29;

	reg [4:0] state;
	// A rising HSYNC already owns this edge, even before the FSM advances.
	assign snap_dma_idle = (state == ST_IDLE) && !hsync_rising;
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

	// Once the fetch phase is complete, enter the first active channel
	// directly and skip inactive execute slots.  The same routing is used
	// after each channel so a line's execution cadence depends only on the
	// channels captured in active_ch, while retaining channel order.
	wire [4:0] exec_first_state = active_ch[0] ? ST_EXEC0_A :
	                              active_ch[1] ? ST_EXEC1_A :
	                              active_ch[2] ? ST_EXEC2_A : ST_DONE;
	wire [4:0] exec_after0_state = active_ch[1] ? ST_EXEC1_A :
	                               active_ch[2] ? ST_EXEC2_A : ST_DONE;
	wire [4:0] exec_after1_state = active_ch[2] ? ST_EXEC2_A : ST_DONE;

	// Pause is over, or its final tick expires on the current HSYNC edge.
	// Adapted to B20-1 live PPR (S02 p.4, S22 p.10): a PPR write on this edge
	// forces the current prescaler interval to end, ticking pause_cnt immediately.
	wire pause_done0 = (pause_cnt[0] == 12'd0) ||
	                   ((pause_cnt[0] == 12'd1) && ((prescaler_cnt[0] == 8'd0) || ppr0_wr));
	wire pause_done1 = (pause_cnt[1] == 12'd0) ||
	                   ((pause_cnt[1] == 12'd1) && ((prescaler_cnt[1] == 8'd0) || ppr1_wr));
	wire pause_done2 = (pause_cnt[2] == 12'd0) ||
	                   ((pause_cnt[2] == 12'd1) && ((prescaler_cnt[2] == 8'd0) || ppr2_wr));

	integer c;

	always @(posedge clk) begin
		if (reset) begin
			hsync_d        <= 1'b0;
			state          <= ST_IDLE;
			active_ch      <= 3'd0;
			dcsr_ena_clr   <= 3'd0;
			dma_int_set    <= 3'd0;
			ram_req        <= 1'b0;
			ram_addr       <= 16'd0;
			dma_load_owner <= 1'b0;
			dma_load_busy  <= 1'b0;
			load_extra     <= 2'd0;
			load_extension <= 1'b0;
			psg_bdir       <= 1'b0;
			psg_bc1        <= 1'b0;
			psg_dout       <= 8'd0;
			psg_active     <= 1'b0;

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
			dcsr_ena_clr   <= 3'd0;
			dma_int_set    <= 3'd0;
			ram_req        <= 1'b0;
			ram_addr       <= 16'd0;
			dma_load_owner <= 1'b0;
			dma_load_busy  <= 1'b0;
			load_extra     <= 2'd0;
			load_extension <= 1'b0;
			psg_bdir       <= 1'b0;
			psg_bc1        <= 1'b0;
			psg_dout       <= 8'd0;
			psg_active     <= 1'b0;

			sar_cur[0]       <= {sar0_hi, sar0_lo};
			sar_cur[1]       <= {sar1_hi, sar1_lo};
			sar_cur[2]       <= {sar2_hi, sar2_lo};
			pause_cnt[0]     <= sna_pause_cnt0;
			pause_cnt[1]     <= sna_pause_cnt1;
			pause_cnt[2]     <= sna_pause_cnt2;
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

			// Handle CPU writes to SAR registers
			if (sar0_wr) sar_cur[0] <= {sar0_hi, sar0_lo};
			if (sar1_wr) sar_cur[1] <= {sar1_hi, sar1_lo};
			if (sar2_wr) sar_cur[2] <= {sar2_hi, sar2_lo};

			// HSYNC leading edge starts DMA line cycle
			// B20-1 live PPR (S02 p.4 immediate, S22 p.10 iteration
			// advance; see Plus probe results): a PPR write forces
			// the current prescaler interval to end. On the HSYNC edge
			// that means one tick with the new PPR reload, whether the
			// edge is natural (prescaler==0) or forced (ppr_wr). A pulse
			// coinciding with this edge shares that single tick (one
			// natural/forced event total, reload wins over reset): the
			// exact same-64MHz-cycle priority is a deterministic model
			// convention, not measured silicon. active_ch still uses the
			// old pause count, preserving the existing dispatch cadence.
			if (hsync_rising) begin
				// Advance Pause counters for all enabled channels
				for (c = 0; c < 3; c = c + 1) begin
					if (dcsr_ena[c] && (pause_cnt[c] > 12'd0)) begin
						if ((prescaler_cnt[c] == 8'd0) ||
						    ((c == 0) ? ppr0_wr : (c == 1) ? ppr1_wr : ppr2_wr)) begin
							prescaler_cnt[c] <= (c == 0) ? ppr0 : (c == 1) ? ppr1 : ppr2;
							pause_cnt[c]     <= pause_cnt[c] - 12'd1;
						end
						else begin
							prescaler_cnt[c] <= prescaler_cnt[c] - 8'd1;
						end
					end
				end

				// Snapshot active channels: enabled and either not pausing or
				// expiring the last prescaled tick on this edge.  Arnold V
				// §2.6 gives a N*(PPR+1) line delay without saying whether the
				// PAUSE line counts; the Sonic title chain (PPR 0, repeated
				// PAUSE 7 / INT) interrupts every 8 lines on AmSpirit, so the
				// expiry line itself executes the next instruction.
				active_ch[0] <= dcsr_ena[0] && pause_done0;
				active_ch[1] <= dcsr_ena[1] && pause_done1;
				active_ch[2] <= dcsr_ena[2] && pause_done2;

				state <= ST_DEAD;
			end
			else begin
				// Outside HSYNC a live write forces the prescaler to 0
				// while its channel is actively pausing (enabled and
				// pause_cnt>0), so the next HSYNC expires one existing
				// iteration and reloads the new PPR. No effect while not
				// pausing. A disabled channel with a suspended pause
				// keeps its prescaler (preserved suspend): documented
				// model choice, no broad redesign. Reset/sna_load
				// branches above dominate unconditionally.
				if (ppr0_wr && dcsr_ena[0] && (pause_cnt[0] > 12'd0))
					prescaler_cnt[0] <= 8'd0;
				if (ppr1_wr && dcsr_ena[1] && (pause_cnt[1] > 12'd0))
					prescaler_cnt[1] <= 8'd0;
				if (ppr2_wr && dcsr_ena[2] && (pause_cnt[2] > 12'd0))
					prescaler_cnt[2] <= 8'd0;
				if (cclk_en_p) begin
				case (state)
				ST_IDLE: begin
					dma_load_owner <= 1'b0;
					dma_load_busy  <= 1'b0;
					psg_active     <= 1'b0;
					psg_bdir       <= 1'b0;
					psg_bc1        <= 1'b0;
				end

				// 1 dead cycle (1us) after HSYNC leading edge
				ST_DEAD: begin
					ram_req <= 1'b0;
					if (|active_ch) begin
						if (active_ch[0]) begin
							// The Arnold V timing rule provides one fetch cycle for
							// each active channel, in channel order.  Select the
							// first active channel here so an inactive lower-numbered
							// channel does not consume a fetch slot.
							state    <= ST_FETCH0;
							ram_req  <= 1'b1;
							ram_addr <= {sar_cur[0][15:1], 1'b0};
						end
						else if (active_ch[1]) begin
							state    <= ST_FETCH1;
							ram_req  <= 1'b1;
							ram_addr <= {sar_cur[1][15:1], 1'b0};
						end
						else begin
							state    <= ST_FETCH2;
							ram_req  <= 1'b1;
							ram_addr <= {sar_cur[2][15:1], 1'b0};
						end
					end
					else begin
						state <= ST_IDLE;
					end
				end

				// Channel 0 fetch
				ST_FETCH0: begin
					if (active_ch[0]) begin
						instr[0]   <= ram_data;
						sar_cur[0] <= sar_cur[0] + 16'd2;
					end
					if (active_ch[1]) begin
						ram_req  <= 1'b1;
						ram_addr <= {sar_cur[1][15:1], 1'b0};
						state    <= ST_FETCH1;
					end
					else if (active_ch[2]) begin
						ram_req  <= 1'b1;
						ram_addr <= {sar_cur[2][15:1], 1'b0};
						state    <= ST_FETCH2;
					end
					else begin
						ram_req  <= 1'b0;
						state    <= exec_first_state;
					end
				end

				// Channel 1 fetch
				ST_FETCH1: begin
					if (active_ch[1]) begin
						instr[1]   <= ram_data;
						sar_cur[1] <= sar_cur[1] + 16'd2;
					end
					if (active_ch[2]) begin
						ram_req  <= 1'b1;
						ram_addr <= {sar_cur[2][15:1], 1'b0};
						state    <= ST_FETCH2;
					end
					else begin
						ram_req  <= 1'b0;
						state    <= exec_first_state;
					end
				end

				// Channel 2 fetch
				ST_FETCH2: begin
					if (active_ch[2]) begin
						instr[2]   <= ram_data;
						sar_cur[2] <= sar_cur[2] + 16'd2;
					end
					ram_req <= 1'b0;
					state   <= exec_first_state;
				end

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
							psg_dout       <= {4'h0, instr[0][11:8]};
							state          <= ST_EXEC0_B;
						end
						else if (instr[0][14] && instr[0][13] && instr[0][0] && !instr[0][5]) begin
							// Reserved no-op: Quasar's REPEAT|LOOP example conflicts
							// with the retained ordinary N+1 LOOP count convention.
							// Defer this combination, including its other operation bits.
							state <= exec_after0_state;
						end
						else begin
							if (instr[0][12] && ((instr[0][11:0] != 12'd0) || instr[0][13])) begin
								pause_cnt[0] <= instr[0][11:0];
								prescaler_cnt[0] <= ppr0;
							end
							// Preserve ordinary REPEAT0's existing NOP convention;
							// PAUSE|REPEAT retains its existing zero assignments.
							if (instr[0][13] && ((instr[0][11:0] != 12'd0) || instr[0][12])) begin
								loop_cnt[0] <= instr[0][11:0];
								loop_addr[0] <= sar_cur[0];
							end
							if (instr[0][14]) begin
								if (instr[0][5]) dcsr_ena_clr[0] <= 1'b1;
								if (instr[0][4]) dma_int_set[0] <= 1'b1;
								// Quasar L'ASIC, "1 + 1 = ?": STOP suppresses LOOP.
								// Control-only LOOP retains the ordinary count convention.
								if (instr[0][0] && !instr[0][5] &&
								    (loop_cnt[0] != 12'd0)) begin
									sar_cur[0] <= loop_addr[0];
									loop_cnt[0] <= loop_cnt[0] - 12'd1;
								end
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
					psg_dout <= instr[0][7:0];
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
							psg_dout       <= {4'h0, instr[1][11:8]};
							state          <= ST_EXEC1_B;
						end
						else if (instr[1][14] && instr[1][13] && instr[1][0] && !instr[1][5]) begin
							// Reserved no-op: Quasar's REPEAT|LOOP example conflicts
							// with the retained ordinary N+1 LOOP count convention.
							// Defer this combination, including its other operation bits.
							state <= exec_after1_state;
						end
						else begin
							if (instr[1][12] && ((instr[1][11:0] != 12'd0) || instr[1][13])) begin
								pause_cnt[1] <= instr[1][11:0];
								prescaler_cnt[1] <= ppr1;
							end
							// Preserve ordinary REPEAT0's existing NOP convention;
							// PAUSE|REPEAT retains its existing zero assignments.
							if (instr[1][13] && ((instr[1][11:0] != 12'd0) || instr[1][12])) begin
								loop_cnt[1] <= instr[1][11:0];
								loop_addr[1] <= sar_cur[1];
							end
							if (instr[1][14]) begin
								if (instr[1][5]) dcsr_ena_clr[1] <= 1'b1;
								if (instr[1][4]) dma_int_set[1] <= 1'b1;
								// Quasar L'ASIC, "1 + 1 = ?": STOP suppresses LOOP.
								// Control-only LOOP retains the ordinary count convention.
								if (instr[1][0] && !instr[1][5] &&
								    (loop_cnt[1] != 12'd0)) begin
									sar_cur[1] <= loop_addr[1];
									loop_cnt[1] <= loop_cnt[1] - 12'd1;
								end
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
					psg_dout <= instr[1][7:0];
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
							psg_dout       <= {4'h0, instr[2][11:8]};
							state          <= ST_EXEC2_B;
						end
						else if (instr[2][14] && instr[2][13] && instr[2][0] && !instr[2][5]) begin
							// Reserved no-op: Quasar's REPEAT|LOOP example conflicts
							// with the retained ordinary N+1 LOOP count convention.
							// Defer this combination, including its other operation bits.
							state <= ST_DONE;
						end
						else begin
							if (instr[2][12] && ((instr[2][11:0] != 12'd0) || instr[2][13])) begin
								pause_cnt[2] <= instr[2][11:0];
								prescaler_cnt[2] <= ppr2;
							end
							// Preserve ordinary REPEAT0's existing NOP convention;
							// PAUSE|REPEAT retains its existing zero assignments.
							if (instr[2][13] && ((instr[2][11:0] != 12'd0) || instr[2][12])) begin
								loop_cnt[2] <= instr[2][11:0];
								loop_addr[2] <= sar_cur[2];
							end
							if (instr[2][14]) begin
								if (instr[2][5]) dcsr_ena_clr[2] <= 1'b1;
								if (instr[2][4]) dma_int_set[2] <= 1'b1;
								// Quasar L'ASIC, "1 + 1 = ?": STOP suppresses LOOP.
								// Control-only LOOP retains the ordinary count convention.
								if (instr[2][0] && !instr[2][5] &&
								    (loop_cnt[2] != 12'd0)) begin
									sar_cur[2] <= loop_addr[2];
									loop_cnt[2] <= loop_cnt[2] - 12'd1;
								end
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
					psg_dout <= instr[2][7:0];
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

endmodule
