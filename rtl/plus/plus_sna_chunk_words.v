// CPC+ payload bytes 0x800..0x8F7. The capture latch holds raw ASIC and
// MMU register state. Expand reserved fields, readback encodings and
// little-endian words only after the capture edge.
module plus_sna_chunk_words
(
	input  [1036:0] plus_state,
	input     [4:0] word_index,
	output   [63:0] word_data
);
	wire [159:0] sprite_x;
	wire [143:0] sprite_y;
	wire [63:0] sprite_mag;
	wire [383:0] palette;
	wire [47:0] control_regs;
	wire [7:0] dcsr_sources;
	wire [23:0] ppr;
	wire [47:0] sar;
	wire [143:0] dma_phase;
	wire asic_page_on, unlocked, unlock_matching, unlock_nonzero;
	wire [1:0] rmr2_pos;
	wire [2:0] rmr2_page;
	wire [3:0] unlock_index;

	assign {sprite_x, sprite_y, sprite_mag, palette, control_regs,
	        dcsr_sources, ppr, sar, dma_phase,
	        asic_page_on, rmr2_pos, rmr2_page, unlocked,
	        unlock_matching, unlock_nonzero, unlock_index} = plus_state;

	wire [31*64-1:0] records;
	genvar i;
	generate
		for (i = 0; i < 16; i = i + 1) begin: g_sprite
			wire [9:0] x = sprite_x[i*10 +: 10];
			wire [8:0] y = sprite_y[i*9 +: 9];
			// Expanding the high bytes follows ASIC position readback.
			wire [7:0] xhi = (&x[9:8]) ? 8'hFF : {6'd0, x[9:8]};
			wire [7:0] yhi = {8{y[8]}};
			assign records[i*64 +: 64] =
				{28'd0, sprite_mag[i*4 +: 4], yhi, y[7:0], xhi, x[7:0]};
		end
		for (i = 0; i < 32; i = i + 1) begin: g_colour
			assign records[(16*64 + i*16) +: 16] = {4'd0, palette[i*12 +: 12]};
		end
		for (i = 0; i < 3; i = i + 1) begin: g_dma
			wire [47:0] phase = dma_phase[i*48 +: 48];
			assign records[(26*64 + i*32) +: 32] =
				{8'd0, ppr[i*8 +: 8], sar[i*16 +: 16]};
			assign records[(28*64 + i*56) +: 56] =
				{phase[47:40], 4'd0, phase[39:28], phase[27:12], 4'd0, phase[11:0]};
		end
	endgenerate

	wire [7:0] dcsr = {dcsr_sources[7] | dcsr_sources[6], dcsr_sources[5:3],
	                   1'b0, dcsr_sources[2:0]};
	wire [7:0] rmr2 = {3'b101, (asic_page_on ? 2'b11 : rmr2_pos), rmr2_page};
	// The detector's post-CD state already waits for a new sync zero.
	wire [3:0] unlock_seq = unlock_matching ? unlock_index + 4'd2 :
	                       {3'b0, unlock_nonzero};

	assign records[24*64 +: 64] = {16'd0, control_regs};
	assign records[25*64 +: 64] = 64'h003F_003F_3F3F_3F3F; // ADC defaults
	assign records[(26*64 + 96) +: 32] = {dcsr, 24'd0};
	assign records[(28*64 + 168) +: 24] = {4'd0, unlock_seq, 7'd0, unlocked, rmr2};

	assign word_data = records[word_index*64 +: 64];
endmodule
