// SNA snapshot drain/apply sequencing for every machine family.
//
// Shares the production Amstrad.sv download -> finish_pending -> apply-count
// transaction with every fixture, so the C++ side never copies the countdown:
// after the download falls, the controller waits for the ordinary snapshot
// writes (!romdl_wait), the SDRAM retire (!boot_wr), the RLE tail
// (!sna_rle_pending) and the CPC+ parser FIFO (!plus_sna_busy), then counts
// down 5 -> 1 and issues two apply pulses. A rejected upload drains in-flight
// writes and releases owner reset without applying snapshot state.
//
// Restore contract. The SNA v3 counters describe the machine just after a
// CRTC character edge E (CPCSE convention: live post-tick C0 at an
// instruction boundary). The restored instruction's M1/T1 began `lead`
// master clocks before E. Two pulses reproduce that phase:
//   sna_start, `lead` clocks before E: the CPU loads its registers and
//     enters M1/T1, and the memory-map owners (RAM configuration, ROM
//     enables and selection, Plus RMR2 / ASIC page mapping) apply, so the
//     opcode read sees the restored map. A Z80 M1 cycle cannot reach an
//     I/O or memory write within one character, so no other owner is
//     observable before E.
//   sna_load, on E: every other owner applies its register file and seeds
//     its counters with the saved post-edge values, replacing that edge's
//     tick. Owners keep the single-pulse SNA_LOAD semantics they have alone.
// With lead 0 both pulses fall on E.
//
// The controller finds E from phase_ready, the selected CCLK_EN_N, which
// recurs every 64 master clocks: it waits for one character edge, counts
// 64 - lead clocks to sna_start, then issues sna_load on the next edge.
//
// Owner reset is held (download / drain / count > 2) and the registered top
// reset therefore releases at least one cycle before the start pulse, so the
// T80 DIRSet load is never held through reset (T80 RESET has priority over
// DIRSet while DIRSet loads independently of CEN). sna_hold gates both T80
// CEN enables until sna_start. sna_busy covers the whole transaction through
// sna_load, for owners that must not act on a half-restored machine. A new
// download rising edge aborts a pending older apply (finish/countdown/load
// clear) so a stale pulse can never fire into the new image's drain.

module sna_apply
(
	input            clk,
	input            sna_download,
	input            romdl_wait,
	input            boot_wr,
	input            sna_rle_pending,
	input            sna_abort,
	input            plus_sna_busy,
	input            phase_ready,       // selected CCLK_EN_N
	input      [5:0] lead,              // clocks from M1/T1 to the saved edge

	output reg       finish_pending,
	output reg [2:0] apply_cnt,

	output wire      sna_start,         // CPU and memory map, lead before E
	output wire      sna_load,          // every other owner, on E
	output wire      sna_load_armed,    // qualify with the owner's character edge
	output wire      sna_hold,          // CPU execution hold through start
	output wire      sna_busy,          // hold through sna_load
	output wire      sna_busy_registered, // sna_busy minus the live download
	output wire      owner_reset_hold   // combinational owner reset term
);

	reg       old_sna_download;
	reg       aligning;
	reg [5:0] align_cnt;
	reg       load_on_edge;

	wire immediate = (lead == 6'd0);
	assign sna_start = (apply_cnt == 3'd1) && !sna_abort && !sna_download &&
	                   (immediate ? phase_ready : (aligning && align_cnt == 6'd0));
	assign sna_load_armed = !sna_abort && !sna_download && load_on_edge;
	assign sna_load  = phase_ready && sna_load_armed;
	assign sna_busy  = sna_hold | load_on_edge;
	// The same transaction from registers only. It differs from sna_busy only
	// on the first clock of a new download, for consumers that can show the
	// live level cannot matter to them (see classic_crtc_select).
	assign sna_busy_registered = old_sna_download | finish_pending |
	                             (apply_cnt != 3'd0) | load_on_edge;
	assign sna_hold         = sna_download | old_sna_download |
	                          finish_pending | (apply_cnt != 3'd0);
	assign owner_reset_hold = sna_download | old_sna_download |
	                          finish_pending | (apply_cnt > 3'd2);

	always @(posedge clk) begin
		old_sna_download <= sna_download;
		// A new restore or a reset after the drain cancels both apply
		// pulses. During a download the parser can still be incomplete.
		if ((sna_download && !old_sna_download) ||
		    (sna_abort && (apply_cnt != 0 || load_on_edge))) begin
			finish_pending <= 1'b0;
			apply_cnt <= 3'd0;
			aligning <= 1'b0;
			load_on_edge <= 1'b0;
		end
		else begin
			if (old_sna_download & ~sna_download)
				finish_pending <= 1'b1;
			else if (finish_pending && !romdl_wait && !boot_wr &&
			         !sna_rle_pending && !plus_sna_busy) begin
				finish_pending <= 1'b0;
				apply_cnt <= sna_abort ? 3'd0 : 3'd5;
			end
			else if (apply_cnt > 3'd1 || sna_start)
				apply_cnt <= apply_cnt - 1'd1;

			// Lead is settled by the drain. Arm lead zero as the countdown
			// enters 1, even if that first cycle is already the character edge.
			// For nonzero lead, sna_start still precedes the load edge.
			if (sna_load) load_on_edge <= 1'b0;
			else if ((apply_cnt == 3'd2 && immediate) || sna_start)
				load_on_edge <= 1'b1;

			if (sna_start) aligning <= 1'b0;
			else if (apply_cnt == 3'd1 && !immediate && !aligning && phase_ready) begin
				aligning <= 1'b1;
				align_cnt <= 6'd63 - lead;
			end
			else if (aligning) align_cnt <= align_cnt - 1'd1;
		end
	end

	initial begin
		finish_pending   = 1'b0;
		apply_cnt        = 3'd0;
		old_sna_download = 1'b0;
		aligning         = 1'b0;
		align_cnt        = 6'd0;
		load_on_edge     = 1'b0;
	end

endmodule
