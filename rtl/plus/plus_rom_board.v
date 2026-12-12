// Volatile 32-slot expansion board shared by the two Plus computers.
// Bank 1 pages 060-07F are reserved by rom_loader_route. The CPU reads
// through the ordinary SDRAM port. Only the host can change these pages.
module plus_rom_board
(
	input             clk,
	input             plus_computer,
	input             clear,

	input             ioctl_download,
	input      [15:0] ioctl_index,
	input      [31:0] ioctl_file_ext,
	input      [26:0] ioctl_addr,
	input             ioctl_wr,
	input       [3:0] menu_slot,
	input             write_busy,
	output            write_byte,
	output      [8:0] write_page,
	output reg        hold = 1'b0,
	output reg        refused = 1'b0,

	input       [4:0] read_slot,
	output            present,
	output      [8:0] read_page
);

reg [31:0] fitted = 0;
reg  [4:0] slot;
reg        old_download = 0;
reg        target_ok, seen, full, overflow;

// Main uppercases the extension. F7 uses its low byte for ordinary files.
// The separate add-on protocol can send a 16-bit index with the same low byte.
wire named = ioctl_index == 16'h0047;
wire digit = ioctl_file_ext[7:0] >= "0" && ioctl_file_ext[7:0] <= "9";
wire alpha = ioctl_file_ext[7:0] >= "A" && ioctl_file_ext[7:0] <= "F";
wire [3:0] nibble = ioctl_file_ext[3:0] + (alpha ? 4'd9 : 4'd0);
wire name_ok = named ? ((ioctl_file_ext[31:8] == ".E0" || ioctl_file_ext[31:8] == ".E1") &&
                        (digit || alpha)) : ioctl_file_ext == ".ROM";

assign write_page = {4'b0011, slot};
assign read_page  = {4'b0011, read_slot};
assign present    = fitted[read_slot];

wire payload = hold && ioctl_download && ioctl_wr;
assign write_byte = payload && target_ok && !full && !clear;

always @(posedge clk) begin
	old_download <= ioctl_download;
	refused <= 0;
	// hps_io latches the start address before raising download, then
	// advances once per byte. Main can echo status before sending stop.
	if (ioctl_download && !old_download && plus_computer && (named || ioctl_index == 16'd7)) begin
		hold <= 1;
		slot <= named ? {ioctl_file_ext[8], nibble} : {1'b0, menu_slot};
		target_ok <= name_ok && ioctl_addr == 0;
		seen <= 0;
		full <= 0;
		overflow <= 0;
	end
	if (payload) begin
		seen <= 1;
		// Saturate even if a very large file wraps the host address.
		if (full) overflow <= 1;
		if (&ioctl_addr[13:0]) full <= 1;
	end
	// Keep reset asserted through physical retirement, including a stop
	// already in flight at the final strobe. A partial in-place replacement
	// destroys the previous contents. An empty file touches nothing.
	if (hold && !ioctl_download && !write_busy) begin
		hold <= 0;
		refused <= seen && !(target_ok && full && !overflow);
		if (seen && target_ok) fitted[slot] <= full && !overflow;
	end
	if (clear) begin
		fitted <= 0;
		target_ok <= 0;
	end
end

endmodule
