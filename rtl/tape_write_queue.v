// One-byte CDT download queue shared by Amstrad.sv and the physical-DQ
// SDRAM fixture (B8-7). Hold the address and data together until ACK.
// sdram.v captures both at admission and acknowledges at STATE_READ so
// the next IDLE arbitration sees the request cleared or replaced.
//
// The HPS sender stalls on ioctl_wait and cannot retry a lost strobe.
// Release wait on ACK so the next byte can replace the draining byte.

module tape_write_queue
(
	input             clk,
	input             reset,          // machine reset: dominates, clears all
	input             clear,          // reset | Fn[2]: clears logical metadata
	input             tape_download,
	input             ioctl_wr,
	input       [7:0] ioctl_dout,
	input      [26:0] ioctl_addr,
	input             tape_wr_ack,    // synchronous acknowledge from sdram.v
	input      [22:0] tape_play_addr, // parked playback address (0 during download)
	output reg        tape_wr,        // held write request to sdram.v
	output reg  [7:0] tape_din,       // pending payload (drains unchanged)
	output     [22:0] tape_queued_addr, // logical last accepted download address
	output     [22:0] tape_addr,      // owned address to sdram.v
	output            tape_wait,      // ioctl backpressure
	output            tape_pending    // outstanding write (held request)
);

	reg [21:0] accepted_addr;
	reg        metadata_valid;

	// Bank 3 at 0x480000 and above belongs to CRO. Check the full offset
	// before narrowing it so a large download cannot wrap into tape storage.
	wire accept = tape_download && ioctl_wr && ioctl_addr < 27'h0380000 &&
	              (!tape_wr || tape_wr_ack);

	// Fn[2] hides the last address even on acceptance. A pending write
	// still owns the address and holds playback in reset after download ends.
	assign tape_queued_addr = metadata_valid ? {1'b0, accepted_addr} : 23'd0;
	assign tape_addr = tape_wr ? {1'b0, accepted_addr} :
	                   (tape_download ? tape_queued_addr : tape_play_addr);
	assign tape_wait = tape_download & tape_wr & ~tape_wr_ack;
	assign tape_pending = tape_wr;

	initial begin
		tape_wr = 1'b0;
		tape_din = 8'h00;
		accepted_addr = 22'd0;
		metadata_valid = 1'b0;
	end

	always @(posedge clk) begin
		// Reset discards the queue. A write already admitted by SDRAM may finish.
		if (reset) begin
			tape_wr <= 1'b0;
			tape_din <= 8'h00;
			accepted_addr <= 22'd0;
			metadata_valid <= 1'b0;
		end
		else begin
			if (accept) begin
				tape_wr <= 1'b1;
				tape_din <= ioctl_dout;
				accepted_addr <= ioctl_addr[21:0];
			end
			else if (tape_wr_ack)
				tape_wr <= 1'b0;

			if (clear)
				metadata_valid <= 1'b0;
			else if (accept)
				metadata_valid <= 1'b1;
		end
	end

endmodule
