// Real ASIC-page, sprite and RGB pipeline wired at the motherboard boundary.
// Drive bus writes between dots and on the RGB sampling edge.
module sprite_rgb_phase_lane (
	input clock, reset, pixen, clken, sna_load,
	input [143:0] sna_regs,
	input mem_wr, mem_rd,
	input [13:0] addr,
	input [7:0] data,
	output [49:0] pixels,
	output [230:0] video_state,
	output [399:0] page_state,
	output hwrap
);
	wire [7:0] hcc, cpu_data, crtc_data, snap_spr_data;
	wire [6:0] line;
	wire [4:0] row, ra, pen, pal_addr, snap_addr;
	wire [3:0] acc_idx, wr_data, spr_idx, x_idx, snap_hsc, snap_vsc;
	wire [11:0] wr_addr, spr_rgb, pal_rgb, rgb;
	wire [13:0] ma;
	wire [15:0] spr_win;
	wire [159:0] spr_x;
	wire [143:0] spr_y, snap_regs;
	wire [63:0] spr_mag;
	wire [179:0] spr_pal;
	wire [383:0] snap_pal;
	wire [6:0] snap_dcsr;
	wire [7:0] sscr, splt, ssa_hi, ssa_lo;
	wire hs, hs_rearm, vs, de, field, frame_field, progressive, adj;
	wire acc_en, wr_en, x_moved, spr_en, read_driven;

	asic_regs page (
		.clk(clock), .reset(reset), .asic_cs(1'b1), .mem_wr(mem_wr), .mem_rd(mem_rd),
		.A(addr), .D_in(data), .D_out(cpu_data), .read_driven(read_driven),
		.leg_pal_wr(1'b0), .leg_pal_addr(5'd0), .leg_pal_data(5'd0),
		.leg_border(5'd16), .leg_inkr(80'd0), .pal_raddr(pal_addr), .pal_rdata(pal_rgb),
		.sscr(sscr), .splt(splt), .ssa_hi(ssa_hi), .ssa_lo(ssa_lo),
		.intack_raster(1'b0), .intack(1'b0), .intack_m1(1'b0), .int_pending(1'b0),
		.dma_int_set(3'd0), .dma_exec(1'b0), .dcsr_ena_clr(3'd0),
		.spr_acc_en(acc_en), .spr_acc_idx(acc_idx),
		.spr_wr_en(wr_en), .spr_wr_addr(wr_addr), .spr_wr_data(wr_data),
		.spr_x_view(spr_x), .spr_x_moved(x_moved), .spr_x_moved_idx(x_idx), .spr_y_view(spr_y), .spr_mag_view(spr_mag), .spr_pal_view(spr_pal),
		.snap_spr_rd(1'b0), .snap_spr_addr(11'd0), .snap_spr_rdata(snap_spr_data),
		.snap_pal(snap_pal), .snap_dcsr(snap_dcsr),
		.sna_wr(1'b0), .sna_addr(14'd0), .sna_data(8'd0)
	);

	// The display copy of the pixels has undefined data when a read meets a
	// write, so the access must blank the sprite being written.
	always @(posedge clock)
		if (!reset && wr_en && (!acc_en || acc_idx != wr_addr[11:8]))
			$fatal(1, "pixel write outside the selected sprite access");

	asic_sprites #(.H_ORIGIN_DOTS(10'd16)) sprites (
		.CLOCK(clock), .nRESET(!reset), .PIXEN(pixen), .CLKEN(clken), .HWRAP(hwrap),
		.LINE(line), .ROW(row), .SPR_X(spr_x), .SPR_Y(spr_y), .SPR_MAG(spr_mag),
		.SPR_X_MOVED(x_moved), .SPR_X_IDX(x_idx),
		.SPR_PAL(spr_pal), .ACC_EN(acc_en), .ACC_IDX(acc_idx),
		.spr_wr_en(wr_en), .spr_wr_addr(wr_addr), .spr_wr_data(wr_data),
		.SPR_EN(spr_en), .SPR_RGB(spr_rgb), .SPR_IDX(spr_idx), .SPR_WIN(spr_win)
	);

	asic_video video (
		.CLOCK(clock), .nRESET(!reset), .PIXEN(pixen), .CLKEN(clken),
		.ENABLE(1'b0), .nCS(1'b1), .R_nW(1'b0), .RS(1'b0), .DI(8'd0), .DO(crtc_data),
		.HSYNC(hs), .HSYNC_WRAP_REARM(hs_rearm),
		.VSYNC(vs), .DE(de), .FIELD(field), .FRAME_FIELD(frame_field), .PROGRESSIVE(progressive),
		.MA(ma), .RA(ra), .HCC(hcc), .LINE(line), .ROW(row), .ADJ(adj),
		.SPLT(splt), .SSA({ssa_hi[5:0], ssa_lo}), .SSCR(sscr),
		.VIDEOD(16'd0), .MODE_UPDATE_EN(1'b0), .GAMODE(2'd0),
		.BORDER_I(5'd16), .INKR_I(80'd0), .RGB_R(rgb[11:8]), .RGB_G(rgb[7:4]),
		.RGB_B(rgb[3:0]), .PEN(pen), .HWRAP(hwrap), .SPR_EN(spr_en), .SPR_RGB(spr_rgb),
		.PAL_EN(1'b1), .PAL_ADDR(pal_addr), .PAL_RGB(pal_rgb),
		.SNA_LOAD(sna_load), .SNA_REGS(sna_regs), .SNA_ADDR(5'd0), .SNA_HCC(8'd0),
		.SNA_LINE(7'd0), .SNA_RASTER(5'd0), .SNA_VTA(5'd0), .SNA_HSW(4'd0), .SNA_VSW(4'd0),
		.SNA_VS(1'b0), .SNA_HS(1'b0), .SNA_ADJ(1'b0), .SNA_MODE(2'd0),
		.SNAP_ADDR(snap_addr), .SNAP_REGS(snap_regs), .SNAP_HSC(snap_hsc), .SNAP_VSC(snap_vsc)
	);

	assign pixels = {spr_win, spr_en, spr_idx, spr_rgb, rgb, pen};
	assign video_state = {sna_load, hwrap, hs, hs_rearm, vs, de, field, frame_field,
	                      progressive, ma, ra, hcc, line, row, adj, pal_addr, pal_rgb,
	                      snap_addr, snap_regs, snap_hsc, snap_vsc, crtc_data};
	assign page_state = {snap_pal, snap_dcsr, cpu_data, read_driven};
endmodule

module sprite_rgb_phase_test;
	bit clock, reset, sna_load, mem_wr, mem_rd;
	bit [143:0] sna_regs;
	bit [13:0] addr;
	bit [7:0] data;
	int cycle;
	wire pixen = cycle % 4 == 0;
	wire clken = cycle % 64 == 0;
	wire hwrap;
	wire [49:0] pixels;
	wire [230:0] video_state;
	wire [399:0] page_state;
	sprite_rgb_phase_lane dut (.*);

`ifdef SPRITE_RGB_REFERENCE
	wire ref_hwrap;
	wire [49:0] ref_pixels;
	wire [230:0] ref_video_state;
	wire [399:0] ref_page_state;
	sprite_rgb_phase_lane_ref reference_lane (
		.pixels(ref_pixels), .video_state(ref_video_state), .page_state(ref_page_state),
		.hwrap(ref_hwrap), .*
	);
`endif

	int samples, visible, seams, sync_masked, border_masked, negative;
	task automatic check;
`ifdef SPRITE_RGB_REFERENCE
		if (cycle > 0) begin
			if (pixels !== ref_pixels || video_state !== ref_video_state || page_state !== ref_page_state)
				$fatal(1, "cycle %0d clock %b: pixels %h reference %h, video %h reference %h, page %h reference %h",
				       cycle, clock, pixels, ref_pixels, video_state, ref_video_state, page_state, ref_page_state);
			samples++;
		end
`endif
	endtask

	task automatic tick(input bit write = 0, input int address = 0,
	                    input int value = 0, input bit read = 0);
		mem_wr = write;
		mem_rd = read;
		addr = 14'(address);
		data = 8'(value);
		#1;
		check();
		if (pixen && !reset) begin
			if (hwrap) seams++;
			if (dut.spr_en) begin
				if (dut.video.pixels.blank) sync_masked++;
				else if (dut.pal_addr[4]) border_masked++; // Border selects entry 16.
				else visible++;
				if (dut.spr_x[10*dut.spr_idx + 8 +: 2] == 2'b11) negative++;
			end
		end
		clock = 1;
		#1;
		check();
		clock = 0;
		cycle++;
	endtask

	task automatic advance_to_start;
		int limit = cycle + 5000;
		while (!hwrap) begin
			tick();
			#1;
			if (cycle > limit) $fatal(1, "missing HWRAP");
		end
		// After the seam, advance to X=8 (24 PIXENs from the -16 origin).
		repeat (97) tick();
	endtask

	localparam BG = 12'h497, COLOUR1 = 12'h2a4, NEW_COLOUR1 = 12'h5ac;
	logic [11:0] expected;

`ifdef SPRITE_RGB_REFERENCE
	int unsigned seed = 32'h64b33f27;
	function automatic int unsigned random_word();
		seed ^= seed << 13;
		seed ^= seed >> 17;
		seed ^= seed << 5;
		return seed;
	endfunction

	int pos, sprite, random_value, x_phase, write_addr, value, mask;
	int phase_coverage [4];
`endif
	initial begin
		reset = 1;
		repeat (4) tick();
		reset = 0;
		// Wide lines exercise HWRAP after the 1024-dot counter has rolled over.
		sna_regs[0 +: 32] = {8'h26, 8'd62, 8'd64, 8'd71};
		sna_regs[48 +: 8] = 8'd1;
		sna_load = 1;
		tick();
		sna_load = 0;
		tick(1, 'h2400, 'h47);
		tick(1, 'h2401, 'h09);
		tick(1, 'h2422, 'h24);
		tick(1, 'h2423, 'h0a);
		for (int p = 0; p < 16; ++p) tick(1, p, 1);
		tick(1, 'h2000, 8);
		tick(1, 'h2004, 'h05);

		for (int kind = 0; kind < 3; ++kind) begin
			// Phase p is the p-th clock of a dot. Phase 4 is the PIXEN edge where
			// RGB is registered, so it still sees the old state.
			// A CPU page write is always stored on phase 1, because the T80 bus
			// changes only on 16 MHz dot enables. `d5_boot --sprite-writes`
			// checks that on the production T80. The pixel lookup needs the
			// clocks after it, so an X or pixel write on phase 2 or 3, which
			// nothing on the board can make, has no defined dot. The palette
			// stays live up to the RGB edge.
			for (int phase = 1; phase <= 4; ++phase) begin
				if (kind != 1 && (phase == 2 || phase == 3)) continue;
				advance_to_start();
				for (int p = 1; p <= 4; ++p) begin
					case (kind)
						0: tick(p == phase, 'h2000, 30);
						1: tick(p == phase, 'h2422, 'h5c);
						2: tick(p == phase, 0, 2);
					endcase
				end
				expected = phase == 4 ? COLOUR1 : kind == 1 ? NEW_COLOUR1 : BG;
				if (dut.rgb !== expected || dut.pen !== 5'd0)
					$fatal(1, "kind %0d phase %0d: expected RGB %h pen 0, got %h %h",
					       kind, phase % 4, expected, dut.rgb, dut.pen);
				tick(1, 'h2000, 8);
				tick(1, 'h2422, 'h24);
				tick(1, 0, 1);
			end
		end

`ifdef SPRITE_RGB_REFERENCE
		// Populate rows on all 16 sprites, including transparent pixels and
		// overlaps. Choose X around the left edge and across the extended line.
		for (int s = 0; s < 16; ++s) begin
			for (int p = 0; p < 256; ++p) tick(1, s*256+p, int'(random_word()));
			pos = s < 4 ? 1020+s : 8 + (s % 4)*5;
			tick(1, 'h2000+s*8, pos & 255);
			tick(1, 'h2001+s*8, pos >> 8);
			tick(1, 'h2004+s*8, ((s % 3)+1)*4 + ((s % 3)+1));
		end
		for (int p = 2; p < 16; ++p) begin
			tick(1, 'h2420+p*2, int'(random_word()));
			tick(1, 'h2421+p*2, int'(random_word()));
		end
		sna_regs[32 +: 8] = 8'd3;
		sna_regs[48 +: 8] = 8'd3;
		sna_regs[72 +: 8] = 8'd7;
		sna_load = 1;
		tick();
		sna_load = 0;

		repeat (260000) begin
			random_value = int'(random_word());
			sprite = int'(random_value[11:8]);
			pos = int'(random_value[27:18]);
			x_phase = cycle % 4;
			case (random_value[6:0])
				0, 1: begin
					write_addr = 'h2000 + 8*sprite;
					value = pos & 255;
					mask = 1;
				end
				2: begin write_addr = 'h2001 + 8*sprite; value = pos >> 8; mask = 1; end
				3: begin write_addr = 'h2002 + 8*sprite; value = pos & 31; mask = 0; end
				4: begin write_addr = 'h2004 + 8*sprite; value = pos & 15; mask = 0; end
				5, 6: begin write_addr = 'h2422 + (pos % 30); value = random_value >> 8; mask = 2; end
				7, 8: begin write_addr = 256*sprite + (pos & 255); value = random_value >> 12; mask = 4; end
				9: begin write_addr = 256*sprite + (pos & 255); mask = 8; end
				default: begin write_addr = 0; mask = 0; end
			endcase
			phase_coverage[x_phase] |= mask;
			tick(random_value[6:0] < 9, write_addr, value, mask == 8);
		end
		foreach (phase_coverage[p])
			if (phase_coverage[p] != 15) $fatal(1, "missed a write/access class on phase %0d", p);
		if (visible < 100 || seams < 50 || sync_masked == 0 || border_masked == 0 || negative == 0)
			$fatal(1, "insufficient trace: visible %0d, seams %0d, HS %0d, border %0d, negative-X %0d",
			       visible, seams, sync_masked, border_masked, negative);
		$display("sprite RGB lockstep PASS (%0d comparisons, %0d visible dots, %0d seams, %0d HS-masked, %0d border-masked, %0d negative-X)",
		         samples, visible, seams, sync_masked, border_masked, negative);
`else
		$display("sprite RGB phase PASS (8 directed RGB/PEN cases)");
`endif
		$finish;
	end
endmodule
