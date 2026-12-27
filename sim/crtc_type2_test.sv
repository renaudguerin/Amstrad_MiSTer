`timescale 1ns/1ps
// Technical information sourced from the "Amstrad CPC CRTC Compendium"
// by Longshot (CC BY-NC-ND 4.0), French v1.11.
module crtc_type2_test;
	reg clock = 0, clken = 0, nclken = 0, nreset = 0;
	reg write_held = 0;
	reg enable = 0, cs_n = 1, read_port = 0, rs = 0;
	reg [7:0] di = 0;
	wire [7:0] dout;
	wire hs, vs, de;
	wire [13:0] ma;
	wire [4:0] ra;
	wire [6:0] snap_row;
	wire [4:0] snap_line;

	crtc_type2 dut (
		.CLOCK(clock), .CLKEN(clken), .nCLKEN(nclken), .nRESET(nreset),
		.ENABLE(enable), .WRITE_HELD(write_held),
		.nCS(cs_n), .R_nW(read_port), .RS(rs), .DI(di), .DO(dout),
		.SNA_LOAD(1'b0), .SNA_V3(1'b0),
		.SNA_ADDR('0), .SNA_REGS('0), .SNA_HCC('0), .SNA_ROW('0),
		.SNA_LINE('0), .SNA_VTA('0), .SNA_HSC('0), .SNA_VSW('0),
		.SNA_HS('0), .SNA_VS('0), .SNA_ADJ('0),
		.SNAP_ADDR(), .SNAP_REGS(), .SNAP_HCC(), .SNAP_ROW(snap_row), .SNAP_LINE(snap_line),
		.SNAP_C5(), .SNAP_HSC(), .SNAP_VSW_ELAPSED(), .SNAP_IN_ADJ(),
		.SNAP_HSYNC(), .SNAP_VSYNC_R(),
		.HSYNC(hs), .VSYNC(vs), .DE(de), .MA(ma), .RA(ra));

	task automatic clock_edge(input bit character);
		clken = character;
		#5 clock = 1;
		#5 clock = 0;
		clken = 0;
	endtask

	// The HSYNC pin follows the character edge by one master clock, so a
	// character step also clocks once more before callers sample outputs.
	task automatic step(input bit character);
		clock_edge(character);
		if (character) clock_edge(0);
	endtask

	task automatic bus_write(input bit data_port, input logic [7:0] value);
		enable = 1;
		cs_n = 0;
		read_port = 0;
		rs = data_port;
		di = value;
		step(0);
		enable = 0;
	endtask

	task automatic write_reg(input logic [7:0] addr, value);
		bus_write(0, addr);
		bus_write(1, value);
	endtask

	task automatic verify_read(input bit data_port, input logic [7:0] expected);
		enable = 1;
		read_port = 1;
		rs = data_port;
		#1;
		if (dout !== expected)
			$fatal(1, "port %b read %02x, expected %02x", data_port, dout, expected);
		enable = 0;
	endtask

	task automatic set_timing(input logic [7:0] sync_width);
		write_reg(0, 31);
		write_reg(1, 8);
		write_reg(2, 12);
		write_reg(3, sync_width);
		write_reg(4, 19);
		write_reg(5, 3);
		write_reg(6, 12);
		write_reg(7, 5);
		write_reg(8, 8'h30);
		write_reg(9, 1);
		write_reg(12, 8'h12);
		write_reg(13, 8'h80);
	endtask

	task automatic find_origin(input int last_raster = 1, input logic [4:0] first_ra = 0);
		for (int tick = 0; tick < 3 * (20 * (last_raster + 1) + 3) * 32; tick++) begin
			step(1);
			if (ma == 14'h1280 && ra == first_ra && de) return;
		end
		$fatal(1, "no frame at the programmed origin");
	endtask

	// C2-VSYNC-MIDPOINT. Replay CO 02DA from its live R7 write at C0=1.
	// The photo distinguishes odd and even onset. The exact even edge
	// follows ACCC FR §19.7.2 p.219.
	task automatic verify_live_r7(input bit odd, input logic [7:0] r7, input int expected);
		int word_seen;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h0e);
		write_reg(0, 63);
		write_reg(2, 46);
		write_reg(4, 77);
		write_reg(7, 127);
		write_reg(8, 3);
		write_reg(9, 7);
		for (int tick = 0; tick < 3 * 78 * 8 * 64; tick++) begin
			step(1);
			if (ma == 14'h1280 && ra == {4'd0, odd} && de && snap_row == 0 && snap_line == 0)
				break;
		end
		if (ma != 14'h1280 || ra != {4'd0, odd} || !de || snap_row != 0 || snap_line != 0 || vs)
			$fatal(1, "CO: no clean field origin, odd=%b", odd);
		// T80 writes on raster 0 of odd fields and raster 1 of even fields.
		if (!odd) repeat (64) step(1);
		step(1);
		if (snap_row != 0 || snap_line != {4'd0, !odd})
			$fatal(1, "CO: wrong live write raster, odd=%b", odd);
		write_reg(7, r7);
		// SHAKER starts at 0040, adds 0010 per IN and polls at C0=25,
		// then every 16 characters. The production T80 replay supplies
		// the polling schedule and the original CPC supplies the words.
		word_seen = 64;
		for (int x = 1; x <= 78 * 8 * 64; x++) begin
			if (r7 == 0 && x <= 31 && vs !== (odd || x >= 31))
				$fatal(1, "CO: live R7=0 odd=%b C0=%0d VSYNC=%b", odd, x, vs);
			if (x >= 25 && (x - 25) % 16 == 0) begin
				word_seen += 16;
				if (vs) break;
			end
			step(1);
		end
		if (word_seen != expected)
			$fatal(1, "CO: odd=%b R7=%0d got %04x expected %04x", odd, r7, word_seen, expected);
	endtask

	// MODEL LIMIT [C2-VSYNC-MIDPOINT]: withdrawing the match before
	// the midpoint cancels it. A fresh match afterwards starts at once.
	task automatic verify_r7_retrigger;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'hf3);
		write_reg(2, 24);
		write_reg(7, 127);
		write_reg(8, 3);
		find_origin(1, 0);
		repeat (4) step(1);
		write_reg(7, 0);
		repeat (5) step(1);
		write_reg(7, 127);
		repeat (10) step(1);
		if (vs) $fatal(1, "cancelled R7 match reached VSYNC");
		write_reg(7, 0);
		if (!vs) $fatal(1, "lost R7 match after midpoint");
	endtask

	task automatic verify_mid_vsync(input logic [7:0] mode, sync_row, input bit ghost);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'hf3);
		write_reg(2, ghost ? 8'd12 : 8'd18);
		write_reg(7, sync_row);
		write_reg(8, mode);
		find_origin(1, mode[1:0] == 3 ? 5'd1 : 5'd0);

		// The first programmed frame is odd. Even interlace starts at
		// C0=R0/2=15, including when R7 is the new frame's origin
	// (FR §19.7.2 p.219). Both phases count 16 C0=0 edges,
	// independent of the R3 high nibble (FR §16.1 p.161).
		for (int field = 0; field < 2; field++) begin
		int onset, release_tick;
			bit hidden;
			onset = 2 * int'(sync_row) * 32 + (field == 1 && mode[0] ? 15 : 0);
		release_tick = (2 * int'(sync_row) + 16) * 32;
			hidden = ghost && field == 1;
			for (int tick = 0; tick < 43 * 32; tick++) begin
			if (vs !== (!hidden && tick >= onset && tick < release_tick))
					$fatal(1, "R8=%02x R7=%0d field=%0d x=%0d y=%0d ghost=%0b VSYNC=%0b",
					       mode, sync_row, field, tick % 32, tick / 32, ghost, vs);
				if (hidden && tick == onset + 1) begin
					// The midpoint coincides with the HSYNC release
					// character. Once clear, a progressive R7 trigger
					// still cannot bypass the ghost (FR §16.4.3 p.171).
					write_reg(8, 8'h30);
					write_reg(7, 127);
					write_reg(7, sync_row);
					if (vs) $fatal(1, "MID-VSYNC ghost did not consume the sync interval");
				end
				step(1);
			end
		end
	endtask


	// FR §19.6.3 pp.217–218: the extra line follows the R5 lines
	// when the reaching-R6 latch selects an incoming odd field.
	// With R0=31 and R5=3, the two physical VSYNC periods differ
	// by only two characters, despite alternating midpoint onset.
	task automatic verify_extra_interlace_line(input logic [7:0] mode, input bit hold_r6);
		int rise_ticks[5];
		int rises = 0;
		int frame_ticks = (hold_r6 ? 40 : 43) * 32;
		bit old_vs = 0;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'hf3);
		if (hold_r6) write_reg(5, 0);
		write_reg(2, 18);
		write_reg(8, mode);
		find_origin(1, mode[1:0] == 3 ? 5'd1 : 5'd0);

		for (int tick = 0; tick < 5 * 44 * 32; tick++) begin
			// The first field is odd. On the following, even field,
			// move R6 just past R4 after its row captured next parity.
			// The extra line alone reaches C4=20 and must not relatch it.
			if (hold_r6 && tick == frame_ticks + 25 * 32) write_reg(6, 20);
			if (vs && !old_vs) begin
				rise_ticks[rises] = tick;
				rises++;
				if (rises == 5) break;
			end
			old_vs = vs;
			step(1);
		end
		if (rises != 5) $fatal(1, "R8=%02x did not emit five VSYNC pulses", mode);
		if (rise_ticks[1] - rise_ticks[0] != frame_ticks + 15 ||
		    rise_ticks[2] - rise_ticks[1] != frame_ticks + 17)
			$fatal(1, "R8=%02x interlace periods were %0d and %0d, expected %0d and %0d",
			       mode, rise_ticks[1] - rise_ticks[0], rise_ticks[2] - rise_ticks[1],
			       frame_ticks + 15, frame_ticks + 17);
		if (hold_r6) begin
			if (rise_ticks[3] - rise_ticks[2] != frame_ticks + 32 ||
			    rise_ticks[4] - rise_ticks[3] != frame_ticks + 32)
				$fatal(1, "unreachable R6 lost the repeated extra line with held odd parity");
		end else begin
			if (rise_ticks[3] - rise_ticks[2] != frame_ticks + 15 ||
			    rise_ticks[4] - rise_ticks[3] != frame_ticks + 17)
				$fatal(1, "R8=%02x did not repeat the two field lengths", mode);
		end
	endtask


	// FR §19.6.3 p.218: disabling IVM during the extra line
	// leaves C4 above R4 and resumes ordinary raster counting.
	task automatic verify_cancel_extra_interlace_line;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'hf3);
		write_reg(5, 0);
		write_reg(8, 8'h33);
		find_origin(1, 5'd1);
		repeat (80 * 32 + 2) step(1);
		if (de || ra !== 5'd0 || vs)
			$fatal(1, "expected extra line on the outgoing even field");
		write_reg(8, 8'h30);
		// Probe C4 after leaving interlace so the match is immediate.
		write_reg(7, 20);
		if (!vs) $fatal(1, "the extra line did not reach C4=20");
		repeat (30) step(1);
		if (de || ra !== 5'd1)
			$fatal(1, "clearing IVM prematurely reset C4/C9 after the extra line");
	endtask

	// FR §19.6.3 p.218: turning on IVM on line zero of an odd
	// frame inserts a new line zero. The even frame advances normally.
	task automatic verify_ivm_entry_on_origin(input int character, input bit odd,
	                                         input bit on_wrap = 0, input bit clear_ivm = 0);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'hf3);
		write_reg(9, 3);
		find_origin(3);
		if (!odd) repeat (83 * 32) step(1);

		repeat (character) step(1);
		if (on_wrap) begin
			bus_write(0, 8);
			enable = 1;
			rs = 1;
			di = 8'h33;
			step(1);
			enable = 0;
		end else begin
			write_reg(8, 8'h33);
			if (ra !== {4'd0, odd})
				$fatal(1, "IVM entry at C0=%0d did not select the current field on RA", character);
			if (clear_ivm) write_reg(8, 8'h30);
			repeat (32 - character) step(1);
		end
		if (ma !== 14'h1280 || !de || ra !== (odd || clear_ivm ? 5'd1 : 5'd2))
			$fatal(1, "IVM entry at C0=%0d odd=%0b started the next line at MA=%04x RA=%0d DE=%0b",
			       character, odd, ma, ra, de);
		if (odd && !clear_ivm) begin
			repeat (32) step(1);
			if (ma !== 14'h1280 || !de || ra !== 5'd3)
				$fatal(1, "IVM entry inserted more than one odd origin line");
		end
	endtask

	// With R9=1, IVM exposes RA=1 on both rasters of the odd row.
	// R1 is the observable discriminator: an ordinary wrap would
	// transfer the new pointer, while the repeated line keeps MA.
	task automatic verify_ivm_entry_keeps_origin_address;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'hf3);
		find_origin();
		write_reg(8, 8'h33);
		repeat (32) step(1);
		if (ma !== 14'h1280 || ra !== 5'd1 || !de)
			$fatal(1, "IVM repeat transferred MA=%04x RA=%0d DE=%0b", ma, ra, de);
		repeat (32) step(1);
		if (ma !== 14'h1288 || ra !== 5'd1 || !de)
			$fatal(1, "IVM ordinary line lost its R1 transfer, MA=%04x RA=%0d DE=%0b", ma, ra, de);
	endtask

	task automatic verify_ghost_vsync;
		// At x=15 the 3-character HSYNC has just fallen. The whole
		// character still blocks the VSYNC pin (FR §16.4.3 p.171).
		repeat (15) step(1);
		if (hs || vs) $fatal(1, "unexpected sync before the R7 write");
		write_reg(7, 0);
		if (vs) $fatal(1, "R7 write on the character after HSYNC asserted VSYNC");
		step(1);
		write_reg(7, 127);
		write_reg(7, 0);
		if (vs) $fatal(1, "ghost VSYNC did not consume the pending sync interval");

		// The ghost started on y=1. By y=18 the same type of write
		// outside the sync window can reach the pin again.
		repeat (17 * 32 - 15) step(1);
		write_reg(7, 9);
		if (!vs) $fatal(1, "ghost VSYNC did not release the next visible pulse");
	endtask

	task automatic verify_adjustment_wrap;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'hf3);
		find_origin();
		repeat (41 * 32 + 2) step(1);
		if (de) $fatal(1, "expected second R5 adjustment line");

		// C5+1 has passed 1, so the active adjustment continues
		// round the 5-bit counter to that target (FR §11.3.1 p.87).
		write_reg(5, 1);
		for (int tick = 0; tick < 32 * 32 - 2; tick++) begin
			if (de) $fatal(1, "frame restarted before C5 wrapped, tick=%0d", tick);
			step(1);
		end
		if (ma !== 14'h1280 || ra !== 0 || !de)
			$fatal(1, "adjustment did not retire at the wrapped target");
	endtask

	task automatic verify_hsync_collision(input bit late);
		nreset = 0;
		step(0);
		nreset = 1;
		write_reg(0, 3);
		write_reg(2, 1);
		write_reg(3, late ? 10 : 4);
		bus_write(0, 3);

		// R0+1 equals the width. Returning to R2 on the expiry
		// edge holds HSYNC while C3 wraps (FR §15.3.1–2 p.150).
		for (int tick = 0; tick < 22; tick++) begin
			step(1);
			// MODEL LIMIT [C2-R3-JIT] R2 also wins against a live shrink.
			if (late && tick == 4) begin
				repeat (7) step(0);
				bus_write(1, 4);
				repeat (8) step(0);
			end
			if (!hs) $fatal(1, "HSYNC dropped on a simultaneous restart, tick=%0d", tick);
		end
	endtask

	// C2-R3-JIT. Once running, C3 counts from the original start even
	// after R2 moves. End at R0 to expose the outgoing HS level to the
	// next natural VS comparison (FR §15.4.4 p.156).
	task automatic verify_r3_line_end;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(14);
		find_origin();
		repeat (9 * 32) step(1);
		write_reg(2, 21);
		repeat (22) step(1);
		if (!hs) $fatal(1, "expected HS before moving R2");
		write_reg(2, 12);
		repeat (4) step(1);
		bus_write(0, 3);
		repeat (5) step(1);
		rs = 1;
		di = 10;
		for (int phase = 2; phase < 64; phase++) begin
			enable = phase >= 9;
			step(0);
			if (hs !== (phase < 17))
				$fatal(1, "R2 moved during HS, R3=10 at R0, HS=%b phase=%0d", hs, phase);
		end
		step(1);
		enable = 0;
		if (hs || !vs || !de)
			$fatal(1, "R3 release at R0 left HS/VS/DE=%b%b%b", hs, vs, de);
	endtask

	task automatic verify_previous_last_line(input bit previous_match);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h03);
		write_reg(5, 0);
		write_reg(7, 20);
		find_origin();
		repeat (38 * 32 + 12) step(1);
		if (!hs || ra !== 0)
			$fatal(1, "expected HSYNC on the first raster of C4=19");

		// Set C9=R9 during HSYNC, where a live write cannot arm
		// Last Line. Only the blocked case presents that equality
		// on the last HSYNC character (FR §12.4.1 pp.97–98).
		write_reg(9, 0);
		if (!previous_match) write_reg(9, 2);
		repeat (3) step(1);
		if (previous_match) write_reg(9, 2);
		repeat (19) step(1);
		if (hs || ra !== 1 || vs)
			$fatal(1, "expected second raster of C4=19 before the R9 pulse");
		write_reg(9, 0);
		write_reg(9, 1);
		repeat (30) step(1);

		// A write after a retained match must let C4 step to R7=20.
		// The same write after a sampled mismatch reloads the frame.
		if (previous_match ? (!vs || de) : (vs || !de || ma !== 14'h1280))
			$fatal(1, "previous HSYNC match=%0b: VSYNC=%0b DE=%0b MA=%04x",
			       previous_match, vs, de, ma);
	endtask

	task automatic verify_last_line_opening(input bit r9_write, opening, input bit held_strobe = 0,
	                                        input bit deferred_r4 = 0);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h03);
		write_reg(5, 0);
		write_reg(7, 20);
		find_origin();
		repeat (38 * 32 + 2) step(1);
		if (r9_write) write_reg(9, 2);
		if (deferred_r4) bus_write(0, 4);
		repeat (29) step(1);
		if (deferred_r4) begin
			// OUTI presents data before the edge. R4 must still be
			// evaluated on its first enabled clock in C0=0.
			rs = 1;
			di = 21;
			write_held = 1;
			clock_edge(1);
			write_held = 0;
		end else step(1);
		if (!opening) step(1);
		if (hs || ra !== 1 || vs)
			$fatal(1, "expected the opening of the second raster of C4=19");

		// At C0=0 a new R4 can cancel the terminal, while a new
		// R9 cannot create one. One character later the terminal
		// is sticky and a live R9 can create it if it was absent.
		// FR §12.4.1 p.97.
		if (held_strobe) begin
			// Production OUT(C),r straddles a CCLK. Treat the whole
			// strobe as one write in its first character (FR p.97).
			bus_write(0, 9);
			enable = 1;
			rs = 1;
			di = 1;
			step(0);
			step(1);
			step(0);
			enable = 0;
			step(0);
		end else if (deferred_r4) bus_write(1, 21);
		else if (r9_write) write_reg(9, 1);
		else write_reg(4, 21);
		repeat ((opening ? 32 : 31) - int'(held_strobe)) step(1);
		if (opening ? (!vs || de) : (vs || !de || ma !== 14'h1280))
			$fatal(1, "%s at C0=%0d: VSYNC=%0b DE=%0b MA=%04x",
			       r9_write ? "R9" : "R4", !opening, vs, de, ma);
	endtask

	task automatic verify_line_start_sync(
		input logic [7:0] position, width,
		input bit expect_hs, expect_vs, expect_de
	);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(width);
		find_origin();
		write_reg(2, position);
		repeat (10 * 32) step(1);
		// Natural R7 compare sees the outgoing HSYNC, while display
		// enable sees the incoming HSYNC at x=0 (FR §15.6 p.157).
		if ({hs, vs, de} !== {expect_hs, expect_vs, expect_de})
			$fatal(1, "R2=%0d R3=%0d line-start HS/VS/DE was %b%b%b",
			       position, width, hs, vs, de);
	endtask

	// FR §14.7.1 pp.143–144: an OUT(C),r8 that sets R2 to the current
	// C0 still starts HSYNC, later than an earlier R2 write. R3 is counted
	// as usual, and FR §9.3.4.1 p.54 keeps the release character. DSC4's
	// CRTC2 credits split each line this way (R2=22 with R3=2).
	// Each character here has 16 clocks; the held strobe models OUT(C),r8.
	// position=14 writes during the release character of the ordinary
	// R2=12, R3=2 pulse, whose width counter must not carry into the new one.
	task automatic verify_r2_jit(input int position);
		int onset = -1, release_char = -1;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h02);
		find_origin();
		repeat (position) step(1);
		bus_write(0, 2);
		if (hs) $fatal(1, "R2.JIT setup: HSYNC already active at C0=%0d", position);
		enable = 1;
		rs = 1;
		di = 8'(position);
		for (int clk = 0; clk < 14; clk++) begin
			if (clk == 4) enable = 0;
			step(0);
			if (hs && onset < 0) onset = clk;
		end
		if (onset < 0)
			$fatal(1, "R2.JIT: R2=C0=%0d written within the character produced no HSYNC", position);
		if (onset == 0)
			$fatal(1, "R2.JIT: HSYNC rose on the write edge, before the CRTC delay");
		for (int c = position + 1; c < position + 12 && release_char < 0; c++) begin
			step(1);
			if (!hs) release_char = c;
			repeat (14) begin
				step(0);
				if (!hs && release_char < 0)
					$fatal(1, "R2.JIT: HSYNC fell within C0=%0d", c);
			end
		end
		if (release_char != position + 2)
			$fatal(1, "R2.JIT at C0=%0d with R3=2 released HSYNC at C0=%0d, expected %0d",
			       position, release_char, position + 2);
	endtask

	// C2-START-DEADLINE. The old R1 still transfers VMA on entry to
	// C0=R1 (FR §17.4.3 p.186). A later equality in border can transfer
	// again. MODEL LIMIT [C2-R1-LIVE]: moving R1 onto the current C0
	// after entry is too late for an address transfer.
	task automatic verify_r1_transfer(input int x, input logic [7:0] new_r1,
	                                  input logic [13:0] expected);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(3);
		find_origin();
		repeat (32 + x) step(1);
		write_reg(1, new_r1);
		repeat (32 - x) step(1);
		if (ma !== expected || ra !== 0)
			$fatal(1, "R1=8 to %0d at C0=%0d gave MA=%04x RA=%0d, expected %04x/0",
			       new_r1, x, ma, ra, expected);
	endtask

	// C2-TERMINAL-BYTE. The border byte is not an R1 transfer.
	// With R0=3 and R1=4 the pending address stays put, even at the
	// next character row (FR §17.6.2 p.188, remarks 1 and 2).
	task automatic verify_terminal_pointer;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(3);
		find_origin();
		write_reg(1, 4);
		write_reg(0, 3);
		repeat (2) begin
			repeat (3) step(1);
			if (!de || ma !== 14'h1283) $fatal(1, "wrong first byte at R0");
			nclken = 1;
			step(0);
			nclken = 0;
			if (de || ma !== 14'h1283) $fatal(1, "wrong border byte at R0");
			step(1);
			if (!de || ma !== 14'h1280)
				$fatal(1, "terminal border changed next DE=%b MA=%04x", de, ma);
		end
	endtask

	// C2-R6-ZERO-BYTES. R6=0 from frame entry (SHAKER AP 009C).
	// R1 still captures MA and closes the frame. Without R1 the
	// terminal second byte is masked too (FR pp.188,191).
	task automatic verify_zero_r6(input bit wide);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(3);
		write_reg(9, 0);
		write_reg(6, 0);
		repeat (2 * 23 * 32) begin
			step(1);
			if (ma == 14'h1280) break;
		end
		if (ma !== 14'h1280) $fatal(1, "no R6=0 origin");
		for (int x = 0; x < 32; x++) begin
			// Widen after the frame pointer has loaded at the old R1.
			if (wide && x == 4) write_reg(1, 32);
			if (de || ma !== 14'h1280 + 14'(x))
				$fatal(1, "R6=0 first byte C0=%0d DE=%b MA=%04x", x, de, ma);
			nclken = 1;
			step(0);
			nclken = 0;
			if (de !== (x < (wide ? 31 : 8)))
				$fatal(1, "R6=0 second byte C0=%0d DE=%b", x, de);
			step(1);
		end
		// Page 191 describes a missed R1 with R6 restored. With zero
		// held here only the missing address transfer is established.
		if ((!wide && de !== 0) || ma !== (wide ? 14'h1280 : 14'h1288))
			$fatal(1, "R6=0 next row wide=%b DE=%b MA=%04x", wide, de, ma);
	endtask

	// C2-R6-LIVE. C4=0 is ordinary once C9 has left zero. R6 closes
	// display without preventing the row transfer (FR §18.2.2 p.189).
	task automatic verify_second_raster_r6;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(3);
		find_origin();
		repeat (32 + 2) step(1);
		write_reg(6, 0);
		if (!de || ra !== 1) $fatal(1, "expected display on the R6 write");
		// MODEL LIMIT [C2-R6-LIVE]: stored equality closes before
		// the 40010 takes its first byte on nCLKEN.
		step(0);
		if (de) $fatal(1, "R6=0 did not close the second raster");
		repeat (4) step(1);
		write_reg(6, 12);
		repeat (26) step(1);
		if (de || ma !== 14'h1288 || ra !== 0)
			$fatal(1, "after R6 restore DE=%b MA=%04x RA=%0d", de, ma, ra);
	endtask

	task automatic verify_zero_r1_pointer(input int x);
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h03);
		write_reg(4, 0);
		write_reg(5, 0);
		find_origin();
		step(1);
		write_reg(1, 0);
		repeat (31 + x) step(1);

		// R1=0 reloads by AND alone after C0=0 (FR §17.4.3 p.186).
		// MODEL LIMIT [C2-START-DEADLINE]: a write inside C0=0 also
		// follows its entry comparison. #12 AND #30 gives #10, while
		// an ordinary R1 deadline would replace the high byte by #30.
		if (x == 0) write_reg(12, 8'h30);
		else begin
			write_reg(12, 8'h10);
			write_reg(13, 8'hc1);
		end
		repeat (32 - x) step(1);
		if (ma !== 14'h1080 || ra !== 0)
			$fatal(1, "R1=0 write at C0=%0d gave MA=%04x RA=%0d, expected 1080/0", x, ma, ra);
	endtask

	task automatic verify_zero_r1_row_advance;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h03);
		find_origin();
		repeat (32 + 9) step(1);

		// The ordinary row already latched VMA at R1=8. The next
		// line starts at C9=0, where R9=1 forbids a new R1=0 latch.
		write_reg(1, 0);
		repeat (32 - 9) step(1);
		if (ma !== 14'h1288 || ra !== 0)
			$fatal(1, "R1=0 discarded the pending row pointer, MA=%04x", ma);
	endtask

	task automatic verify_hcc_overflow_address;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h03);
		find_origin();
		repeat (32 + 25) step(1);
		write_reg(0, 9);

		// C0 overruns the new R0 and wraps from 255 to 0. This is
		// still the same raster. FR §17.1 p.178 advances MA for
		// every character whether or not it can be displayed.
		repeat (256 - 25) step(1);
		if (ma !== 14'h1380 || ra !== 1 || de)
			$fatal(1, "character overflow rewound MA or started a line, MA=%04x", ma);

		// The second R1 match on the same raster captures the
		// advanced address. The real R0 seam transfers it to the next row.
		repeat (10) step(1);
		if (ma !== 14'h1388 || ra !== 0 || !de)
			$fatal(1, "post-overflow R1 did not capture advanced MA, MA=%04x", ma);
	endtask

	task automatic verify_ivm(input logic [7:0] last_raster, input bit odd_frame);
		logic [13:0] next_row_addr;
		nreset = 0;
		step(0);
		nreset = 1;
		set_timing(8'h03);
		write_reg(6, 2);
		write_reg(9, last_raster);
		find_origin(int'(last_raster));

		// R6 was reached in the preceding progressive frame. The first
		// programmed origin is odd and the next is even (FR §19.5.4 p.213).
		if (!odd_frame) repeat ((20 * (int'(last_raster) + 1) + 3) * 32) step(1);
		repeat (5 * 32 + 3) step(1);
		if (ma !== 14'h1283 || ra !== 5'd5 || !de)
			$fatal(1, "progressive MA/RA changed at the IVM midpoint, MA=%04x RA=%02x", ma, ra);

		// C9.IVM has already reset at C9=3 and advanced once. A new
		// R9 changes the comparator but keeps that counter history. Two
		// R8 writes at C0=3 switch RA without a character clock
		// (FR §19.8.3 pp.227–228).
		write_reg(9, 11);
		write_reg(8, 8'h33);
		if (ma !== 14'h1283 || ra !== {4'd1, odd_frame} || !de)
			$fatal(1, "live R8=3 missed C9.IVM history, MA=%04x RA=%02x", ma, ra);
		write_reg(8, 8'h32);
		if (ma !== 14'h1283 || ra !== 5'd5 || !de)
			$fatal(1, "live R8=2 did not restore progressive RA, MA=%04x RA=%02x", ma, ra);
		write_reg(9, last_raster);
		write_reg(8, 8'h33);

		// R9=7 reaches the VMA capture limit again on the last raster.
		// R9=6 ends the row one raster early, so it repeats the base.
		// Both advance at the next midpoint while C4 stays in row 1
		// (FR §19.4.3 pp.204–205 and §19.8.3 p.227).
		next_row_addr = last_raster[0] ? 14'h1288 : 14'h1280;
		repeat ((int'(last_raster) - 4) * 32 - 3) step(1);
		if (ma !== next_row_addr || ra !== {4'd0, odd_frame} || !de)
			$fatal(1, "R9=%0d IVM row seam MA=%04x RA=%02x", last_raster, ma, ra);
		repeat (4 * 32) step(1);
		if (ma !== next_row_addr + 14'd8 || ra !== {4'd0, odd_frame} || !de)
			$fatal(1, "R9=%0d IVM midpoint MA=%04x RA=%02x", last_raster, ma, ra);
		repeat ((int'(last_raster) - 3) * 32) step(1);
		if (de) $fatal(1, "R9=%0d IVM did not blank at C4=R6", last_raster);
	endtask

	initial begin
		step(0);
		nreset = 1;
		set_timing(8'h10);

		// Skip power-up and find a frame origin at the programmed display address.
		for (int tick = 0; tick < 3 * 43 * 32; tick++) begin
			step(1);
			if (hs) break;
		end
		if (!hs) $fatal(1, "R3 low nibble zero must produce HSYNC (ACCC §14.6)");
		find_origin();
		for (int tick = 0; tick < 43 * 32; tick++) begin
			int x, y;
			x = tick % 32;
			y = tick / 32;
			if (hs !== (x >= 12 && x < 28))
				$fatal(1, "HSYNC mismatch at (%0d,%0d)", x, y);
			if (vs !== (y >= 10 && y < 26))
				$fatal(1, "VSYNC mismatch at (%0d,%0d)", x, y);
			if (de !== (x < 8 && y < 24))
				$fatal(1, "DE mismatch at (%0d,%0d)", x, y);
			if (y < 40 && (ra !== 5'(y % 2) || ma !== 14'('h1280 + 8 * (y / 2) + x)))
				$fatal(1, "MA/RA %04x/%02x mismatch at (%0d,%0d)", ma, ra, x, y);
			step(1);
		end
		if (ma !== 14'h1280 || ra !== 0 || !de)
			$fatal(1, "R5 frame did not return to its display origin");

		// Nonzero R3 uses its horizontal nibble only. R8 display skew is ignored.
		write_reg(3, 8'hf3);
		for (int x = 0; x < 32; x++) begin
			if (hs !== (x >= 12 && x < 15) || de !== (x < 8))
				$fatal(1, "nonzero R3 or display skew mismatch at x=%0d", x);
			step(1);
		end
		verify_ghost_vsync();
		verify_adjustment_wrap();

		// AmSpirit 1.18.3 and FR §21.2.2 p.245 preserve cursor
		// readback through the five-bit register-select aliases.
		write_reg(14, 8'hff);
		verify_read(1, 8'h3f);
		verify_read(0, 8'hff);
		write_reg(15, 8'ha5);
		verify_read(1, 8'ha5);
		bus_write(0, 8'h2e);
		verify_read(1, 8'h3f);
		bus_write(0, 8'h2f);
		verify_read(1, 8'ha5);
		write_reg(16, 8'hff);
		verify_read(1, 8'h00);
		write_reg(17, 8'hff);
		verify_read(1, 8'h00);
		write_reg(31, 8'hff);
		verify_read(1, 8'h00);
		cs_n = 1;
		enable = 1;
		#1;
		if (dout !== 8'hff) $fatal(1, "deselected CRTC must release the data bus");
		enable = 0;
		verify_hsync_collision(0);
		verify_hsync_collision(1);
		verify_previous_last_line(0);
		verify_previous_last_line(1);
		verify_last_line_opening(0, 0);
		verify_last_line_opening(1, 0);
		verify_last_line_opening(1, 1);
		verify_last_line_opening(0, 1);
		verify_last_line_opening(0, 1, 0, 1);
		verify_last_line_opening(1, 0, 1);
		verify_last_line_opening(1, 1, 1);
		verify_line_start_sync(0, 6, 1, 1, 0);
		verify_line_start_sync(18, 14, 0, 0, 1);
		verify_line_start_sync(18, 15, 1, 0, 0);
		verify_r3_line_end();
		verify_r2_jit(20);
		verify_r2_jit(14);
		verify_r1_transfer(7, 255, 14'h1280);
		verify_r1_transfer(8, 255, 14'h1288);
		verify_r1_transfer(9, 16, 14'h1290);
		verify_r1_transfer(16, 16, 14'h1288);
		verify_terminal_pointer();
		verify_second_raster_r6();
		verify_zero_r6(0);
		verify_zero_r6(1);
		verify_zero_r1_pointer(2);
		verify_zero_r1_pointer(0);
		verify_zero_r1_row_advance();
		verify_hcc_overflow_address();
		verify_ivm(7, 1);
		verify_ivm(7, 0);
		verify_ivm(6, 1);
		verify_ivm(6, 0);
		// CO/F offsets +0 and +1 give the same six pin stimuli and words.
		verify_live_r7(1, 60, 'h7840);
		verify_live_r7(1, 30, 'h3c40);
		verify_live_r7(1,  0, 'h0050);
		verify_live_r7(0, 60, 'h7820);
		verify_live_r7(0, 30, 'h3c20);
		verify_live_r7(0,  0, 'h0060);
		verify_r7_retrigger();
		verify_mid_vsync(8'h31, 5, 0);
		verify_mid_vsync(8'h33, 0, 0);
		verify_mid_vsync(8'h32, 5, 0);
		verify_mid_vsync(8'h33, 5, 1);
		verify_extra_interlace_line(8'h31, 0);
		verify_extra_interlace_line(8'h33, 0);
		verify_extra_interlace_line(8'h33, 1);
		verify_cancel_extra_interlace_line();
		verify_ivm_entry_on_origin(0, 1);
		verify_ivm_entry_on_origin(10, 1);
		verify_ivm_entry_on_origin(31, 1);
		verify_ivm_entry_on_origin(10, 0);
		verify_ivm_entry_on_origin(31, 1, 1);
		verify_ivm_entry_on_origin(10, 1, 0, 1);
		verify_ivm_entry_keeps_origin_address();

		$display("PASS CRTC2 progressive timing, R2.JIT, I/O, IVM addressing, MID-VSYNC and extra line");
		$finish;
	end
endmodule
