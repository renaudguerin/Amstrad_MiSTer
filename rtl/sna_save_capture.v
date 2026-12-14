//============================================================================
//  SNA snapshot freeze controller and header latch (B18 slice 4a).
//
//  Reference: the SNA save design, "Freeze point", "Header fields and their
//  sources (classic)".
//
//  Capture policy. CPU registers freeze at the M1/T2 observer (insn_start),
//  but the timing bytes (A9-B4 and the core extension) describe the machine
//  just after the first CRTC character edge at or after that instruction's
//  M1/T1 entry: the CPCSE convention of live post-tick counters at an
//  instruction boundary. An instruction whose predecessor ends with an
//  internal tail (ADD HL,BC, INC HL) enters T1 up to 56 clocks before that
//  edge, so T2 can still fall in the previous character. The extension
//  records the T1-to-edge lead; the apply controller restarts T1 that many
//  clocks before it seeds the counters on the same edge.
//============================================================================

module sna_save_capture #(
	parameter EXT_BASE  = 8'hE8,   // "MiST" magic, then version, lead, state
	parameter EXT_BYTES = 18,      // state bytes after the lead byte
	parameter EXT2_BASE = 8'hB8,   // further state bytes, unused by v3/CPCSE
	parameter EXT2_BYTES = 24
)
(
	input          clk,
	input          reset,          // core reset: cancels everything, hold released
	input          save_req,       // one-clock request pulse (OSD action in 4b)
	input          admit,          // 1 when outside reset, download and snapshot apply
	input          snapshot_ready, // Plus DMA is between scanline transactions
	input          plus_mode,
	input [1036:0] plus_live,      // raw ASIC and MMU FFs, excluding sprite pixel RAM
	input          rampage_ok,     // MMU RAMpage == 3 (no expansion page mapped)
	input          release_req,    // one-clock pulse from the stream (4b) or the test
	input          insn_start,     // T80pa INSN_START
	input          halt_n,         // T80pa halt_n
	input  [211:0] cpu_reg,        // T80pa REG
	input  [8*135-1:0] hw_hdr,     // sna_hw_header output, offsets 0x2E..0xB4
	input          m1,             // CPU M1 (active high)
	input          char_edge,      // selected CCLK_EN_N
	input  [8*(EXT_BYTES+EXT2_BYTES)-1:0] ext, // core timing extension:
	                               // low bytes at EXT_BASE+6.., rest at EXT2_BASE..
	output reg     hold,           // gates both T80pa enables (motherboard save_hold)
	output reg     captured,       // one-clock pulse when header is latched
	output reg     refused,        // one-clock pulse: request refused (rampage_ok low or !admit)
	output reg     cancelled,      // one-clock pulse: pending request cancelled
	output         busy,           // armed or holding
	output reg [2047:0] header,    // latched 256-byte SNA v3 header, byte o at [o*8 +: 8]
	output reg [1036:0] plus_state // immutable for the lifetime of a Plus stream
);

	localparam [1:0] S_IDLE  = 2'd0;
	localparam [1:0] S_ARMED = 2'd1;
	localparam [1:0] S_HELD  = 2'd2;

	localparam [1:0] S_ALIGN = 2'd3;

	reg [1:0] state;
	reg       insn_start_d;

	// Timing sample at the first character edge at or after M1/T1. M1 is
	// first observed low one clock after the T1 entry edge, so an edge on
	// that entry clock is lead 0 and is visible here through edge_d.
	localparam DYN_LO = 8'hA9, DYN_HI = 8'hB4;
	localparam DYN_BYTES = DYN_HI - DYN_LO + 1;
	reg        m1_d, edge_d, edge_seen, sample_valid;
	reg  [5:0] lead_cnt, lead;
	reg  [8*DYN_BYTES-1:0] dyn_sample;
	reg  [8*(EXT_BYTES+EXT2_BYTES)-1:0] ext_sample;
	wire       launch = m1 && !m1_d;
	wire [8*DYN_BYTES-1:0] dyn_live = hw_hdr[(DYN_LO - 8'h2E)*8 +: 8*DYN_BYTES];

	always @(posedge clk) begin
		m1_d   <= m1;
		edge_d <= char_edge;
		if (launch) begin
			sample_valid <= edge_d;
			edge_seen    <= edge_d | char_edge;
			lead         <= {5'd0, char_edge & ~edge_d};
			lead_cnt     <= 6'd2;
			if (edge_d) begin
				dyn_sample <= dyn_live;
				ext_sample <= ext;
			end
		end else begin
			if (!edge_seen) begin
				if (char_edge) begin
					edge_seen <= 1'b1;
					lead      <= lead_cnt;
				end
				if (lead_cnt != 6'd63) lead_cnt <= lead_cnt + 1'd1;
			end
			if (edge_seen && !sample_valid) begin
				dyn_sample   <= dyn_live;
				ext_sample   <= ext;
				sample_valid <= 1'b1;
			end
		end
	end

	wire insn_start_rising = insn_start && !insn_start_d;

	assign busy = (state != S_IDLE);

	wire [15:0] pc_raw = cpu_reg[79:64];
	wire [15:0] pc_adj = halt_n ? pc_raw : (pc_raw - 16'd1);
	wire  [7:0] r_raw  = cpu_reg[47:40];
	wire  [7:0] r_adj  = halt_n ? r_raw : {r_raw[7], (r_raw[6:0] - 7'd1)};

	reg [2047:0] assembled_header;
	integer i;

	always @(*) begin
		assembled_header = {2048{1'b0}};

		// 0x00-0x07: ASCII "MV - SNA"
		assembled_header[8'h00*8 +: 8] = 8'h4D; // 'M'
		assembled_header[8'h01*8 +: 8] = 8'h56; // 'V'
		assembled_header[8'h02*8 +: 8] = 8'h20; // ' '
		assembled_header[8'h03*8 +: 8] = 8'h2D; // '-'
		assembled_header[8'h04*8 +: 8] = 8'h20; // ' '
		assembled_header[8'h05*8 +: 8] = 8'h53; // 'S'
		assembled_header[8'h06*8 +: 8] = 8'h4E; // 'N'
		assembled_header[8'h07*8 +: 8] = 8'h41; // 'A'

		// 0x10: snapshot version 3
		assembled_header[8'h10*8 +: 8] = 8'h03;

		// 0x11-0x2D: Z80 CPU registers (inverse of rtl/sna_cpu_header.v decode)
		assembled_header[8'h11*8 +: 8] = cpu_reg[15:8];    // F
		assembled_header[8'h12*8 +: 8] = cpu_reg[7:0];     // A
		assembled_header[8'h13*8 +: 8] = cpu_reg[87:80];   // C
		assembled_header[8'h14*8 +: 8] = cpu_reg[95:88];   // B
		assembled_header[8'h15*8 +: 8] = cpu_reg[103:96];  // E
		assembled_header[8'h16*8 +: 8] = cpu_reg[111:104]; // D
		assembled_header[8'h17*8 +: 8] = cpu_reg[119:112]; // L
		assembled_header[8'h18*8 +: 8] = cpu_reg[127:120]; // H
		assembled_header[8'h19*8 +: 8] = r_adj;            // R (HALT adjusted)
		assembled_header[8'h1A*8 +: 8] = cpu_reg[39:32];   // I
		assembled_header[8'h1B*8 +: 8] = {7'b0000000, cpu_reg[210]};     // IFF1
		assembled_header[8'h1C*8 +: 8] = {7'b0000000, cpu_reg[211]};     // IFF2
		assembled_header[8'h1D*8 +: 8] = cpu_reg[135:128]; // IX low
		assembled_header[8'h1E*8 +: 8] = cpu_reg[143:136]; // IX high
		assembled_header[8'h1F*8 +: 8] = cpu_reg[199:192]; // IY low
		assembled_header[8'h20*8 +: 8] = cpu_reg[207:200]; // IY high
		assembled_header[8'h21*8 +: 8] = cpu_reg[55:48];   // SP low
		assembled_header[8'h22*8 +: 8] = cpu_reg[63:56];   // SP high
		assembled_header[8'h23*8 +: 8] = pc_adj[7:0];      // PC low (HALT adjusted)
		assembled_header[8'h24*8 +: 8] = pc_adj[15:8];     // PC high (HALT adjusted)
		assembled_header[8'h25*8 +: 8] = {6'b000000, cpu_reg[209:208]}; // IM
		assembled_header[8'h26*8 +: 8] = cpu_reg[31:24];   // F'
		assembled_header[8'h27*8 +: 8] = cpu_reg[23:16];   // A'
		assembled_header[8'h28*8 +: 8] = cpu_reg[151:144]; // C'
		assembled_header[8'h29*8 +: 8] = cpu_reg[159:152]; // B'
		assembled_header[8'h2A*8 +: 8] = cpu_reg[167:160]; // E'
		assembled_header[8'h2B*8 +: 8] = cpu_reg[175:168]; // D'
		assembled_header[8'h2C*8 +: 8] = cpu_reg[183:176]; // L'
		assembled_header[8'h2D*8 +: 8] = cpu_reg[191:184]; // H'

		// 0x2E-0xB4: hardware state from sna_hw_header (135 bytes)
		for (i = 0; i < 135; i = i + 1) begin
			assembled_header[(32'h2E + i)*8 +: 8] = hw_hdr[i*8 +: 8];
		end
		assembled_header[DYN_LO*8 +: 8*DYN_BYTES] = dyn_sample;

		// Core extension: magic, version 2, lead, then owner state. Bump the
		// version with plus_sna_header on any layout change.
		assembled_header[(EXT_BASE + 0)*8 +: 8] = 8'h4D; // 'M'
		assembled_header[(EXT_BASE + 1)*8 +: 8] = 8'h69; // 'i'
		assembled_header[(EXT_BASE + 2)*8 +: 8] = 8'h53; // 'S'
		assembled_header[(EXT_BASE + 3)*8 +: 8] = 8'h54; // 'T'
		assembled_header[(EXT_BASE + 4)*8 +: 8] = 8'h02;
		assembled_header[(EXT_BASE + 5)*8 +: 8] = {2'b00, lead};
		assembled_header[(EXT_BASE + 6)*8 +: 8*EXT_BYTES] = ext_sample[0 +: 8*EXT_BYTES];
		assembled_header[EXT2_BASE*8 +: 8*EXT2_BYTES] = ext_sample[8*EXT_BYTES +: 8*EXT2_BYTES];
	end

	always @(posedge clk) begin
		insn_start_d <= insn_start;

		if (reset) begin
			state        <= S_IDLE;
			hold         <= 1'b0;
			captured     <= 1'b0;
			refused      <= 1'b0;
			cancelled    <= 1'b0;
			header       <= {2048{1'b0}};
			insn_start_d <= 1'b0;
		end else begin
			captured  <= 1'b0;
			refused   <= 1'b0;
			cancelled <= 1'b0;

			case (state)
				S_IDLE: begin
					if (save_req) begin
						if (!admit || !rampage_ok) begin
							refused <= 1'b1;
						end else begin
							state   <= S_ARMED;
						end
					end
				end

				S_ARMED: begin
					if (!admit || save_req) begin
						cancelled <= 1'b1;
						state     <= S_IDLE;
					end else if (insn_start_rising && !rampage_ok) begin
						// The program paged in expansion RAM between request and
						// boundary; the 128K dump would no longer match the header.
						refused <= 1'b1;
						state   <= S_IDLE;
					end else if (insn_start_rising && snapshot_ready) begin
						hold     <= 1'b1;
						state    <= S_ALIGN;
						if (sample_valid) begin
							captured <= 1'b1;
							header   <= assembled_header;
							if (plus_mode) plus_state <= plus_live;
							state    <= S_HELD;
						end
					end
				end

				// The CPU is frozen in M1/T2, before this instruction's
				// character edge. Capture once its timing sample is taken.
				S_ALIGN: begin
					if (sample_valid) begin
						captured <= 1'b1;
						header   <= assembled_header;
						// No formatter on this path. An aborted save never reads
						// this latch, so it needs neither a clear nor initial data.
						if (plus_mode) plus_state <= plus_live;
						state    <= S_HELD;
					end
				end

				S_HELD: begin
					if (release_req) begin
						hold  <= 1'b0;
						state <= S_IDLE;
					end
				end

				default: begin
					state <= S_IDLE;
					hold  <= 1'b0;
				end
			endcase
		end
	end

	initial begin
		state        = S_IDLE;
		hold         = 1'b0;
		captured     = 1'b0;
		refused      = 1'b0;
		cancelled    = 1'b0;
		header       = {2048{1'b0}};
		insn_start_d = 1'b0;
		m1_d         = 1'b0;
		edge_d       = 1'b0;
		edge_seen    = 1'b0;
		sample_valid = 1'b0;
		lead_cnt     = 6'd0;
		lead         = 6'd0;
		dyn_sample   = {8*DYN_BYTES{1'b0}};
		ext_sample   = {8*(EXT_BYTES+EXT2_BYTES){1'b0}};
	end

endmodule
