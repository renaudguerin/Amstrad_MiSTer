// SPDX-License-Identifier: GPL-2.0-or-later
//
// Classic firmware download front end.
//
// Owns the download-time state of ROM-like ioctl transfers (the .eXX page
// parsed from the file extension, the .eZ0 combined-image flag and the
// numbered-slot selection latched for "Load into selected slot") and decodes
// each streamed byte into an SDRAM destination through rom_loader_route.
// The write executor in Amstrad.sv performs the SDRAM write and reports each
// completed write back through write_done.

module classic_rom_loader
(
	input             clk,

	input             ioctl_download,
	input       [7:0] ioctl_index,
	input      [15:0] ioctl_file_ext,  // last two extension characters
	input      [24:14] ioctl_chunk,    // ioctl_addr[24:14]

	input       [1:0] menu_model,
	input       [4:0] menu_slot,       // 0 lower OS, 1..16 upper 0..15

	// One completed SDRAM write by the executor (not the first half of a
	// bank-0 to bank-1 promotion), and whether it hit the last byte of a page.
	input             write_done,
	input             write_last_byte,

	output            rom_download,
	output            addr_valid,
	output      [1:0] initial_bank,
	output      [8:0] dest_a_hi,
	output            promote
);

// B10-3: page/combo have a single sequential driver (the always block
// below); rom_loader_route reads page combinationally and never writes it.
reg   [8:0] page = 0;
reg         combo = 0;
reg   [1:0] selected_bank = 0;
reg   [4:0] selected_slot = 0;
reg         selected_full = 0;
reg         old_download = 0;

wire        route_active;

rom_loader_route rom_loader_route
(
	.ioctl_index(ioctl_index),
	.ioctl_addr(ioctl_chunk),
	.page(page),
	.selected_bank(selected_bank),
	.selected_slot(selected_slot),
	.selected_full(selected_full),
	.rom_active(route_active),
	.addr_valid(addr_valid),
	.initial_bank(initial_bank),
	.dest_a_hi(dest_a_hi),
	.promote_bank0_to_bank1(promote)
);

assign rom_download = ioctl_download && route_active;

always @(posedge clk) begin
	if (write_done) begin
		if (rom_download && ioctl_index == 8'd9 && write_last_byte)
			selected_full <= 1; // never accept a wrapped address
		if (combo && write_last_byte) begin
			combo <= 0;
			page  <= 9'h1FF;
		end
	end

	old_download <= ioctl_download;
	if (~old_download & ioctl_download & rom_download) begin
		if (ioctl_index == 8'd9) begin
			// ROM downloads reset and apply the requested classic model.
			selected_bank <= menu_model;
			selected_slot <= menu_slot;
			selected_full <= 0;
			combo <= 0;
		end else if (ioctl_index != 8'd0) begin
			page <= 9'h1EE; // some unused page for malformed file extension
			combo <= 0;
			if (ioctl_file_ext[15:8] >= "0" && ioctl_file_ext[15:8] <= "9") page[7:4] <= ioctl_file_ext[11:8];
			if (ioctl_file_ext[15:8] >= "A" && ioctl_file_ext[15:8] <= "F") page[7:4] <= ioctl_file_ext[11:8] + 4'd9;
			if (ioctl_file_ext[7:0]  >= "0" && ioctl_file_ext[7:0]  <= "9") page[3:0] <= ioctl_file_ext[3:0];
			if (ioctl_file_ext[7:0]  >= "A" && ioctl_file_ext[7:0]  <= "F") page[3:0] <= ioctl_file_ext[3:0] + 4'd9;
			if (ioctl_file_ext[15:0] == "ZZ") page <= 0;
			if (ioctl_file_ext[15:0] == "Z0") begin page <= 0; combo <= 1; end
		end
	end
end

endmodule
