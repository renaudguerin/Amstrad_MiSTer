// Drain the snapshot stream before releasing the registered owner reset.
// Hold T80 execution through the first selected character edge after the
// countdown. DIRSet loads independently of CEN, so every owner can apply
// on that same edge. V3 counters replace the tick with its post-edge value.
// A new download or abort suppresses even a pending apply on that edge.
//
// V3 restores standard fields only. Owners derive flags from the restored
// counters and registers and rebase edge detectors to the saved levels.
// Other history starts idle. Further seeds need evidence of a shifted
// interrupt or a visible error lasting beyond the first frame.

module sna_apply
(
	input            clk,
	input            sna_download,
	input            romdl_wait,
	input            boot_wr,
	input            sna_rle_pending,
	input            sna_parser_reset,
	input            sna_invalid,
	input            plus_sna_busy,
	input            phase_ready,       // selected CCLK_EN_N

	output wire      sna_prepare,       // select model while owners are in reset
	output wire      sna_load,          // all owners on the character edge
	output wire      sna_hold,          // hold through apply
	output wire      owner_reset_hold   // combinational owner reset term
);

	reg       old_sna_download;
	reg       finish_pending;
	reg [2:0] apply_cnt;

	// Validate at drain and load. Only parser reset masks the prepare
	// edge itself. plus_load_model rejects a simultaneous new download.
	wire sna_abort = sna_parser_reset || sna_invalid;
	assign sna_prepare = !sna_parser_reset && (apply_cnt == 3'd5);
	assign sna_load = (apply_cnt == 3'd1) && phase_ready && !sna_abort && !sna_download;
	assign sna_hold         = sna_download | old_sna_download |
	                          finish_pending | (apply_cnt != 3'd0);
	assign owner_reset_hold = sna_download | old_sna_download |
	                          finish_pending | (apply_cnt > 3'd2);

	always @(posedge clk) begin
		old_sna_download <= sna_download;
		if ((sna_download && !old_sna_download) || (sna_abort && apply_cnt != 0)) begin
			finish_pending <= 1'b0;
			apply_cnt <= 3'd0;
		end
		else begin
			if (old_sna_download & ~sna_download)
				finish_pending <= 1'b1;
			else if (finish_pending && !romdl_wait && !boot_wr &&
			         !sna_rle_pending && !plus_sna_busy) begin
				finish_pending <= 1'b0;
				apply_cnt <= sna_abort ? 3'd0 : 3'd5;
			end
			else if (apply_cnt > 3'd1 || sna_load)
				apply_cnt <= apply_cnt - 1'd1;
		end
	end

	initial begin
		finish_pending   = 1'b0;
		apply_cnt        = 3'd0;
		old_sna_download = 1'b0;
	end

endmodule
