// SPDX-License-Identifier: GPL-2.0-or-later
//
// Classic firmware download front end.
//
// Owns the download-time state of ROM-like ioctl transfers (the .eXX page
// parsed from the file extension, the .eZ0 combined-image flag and the
// model and slot latched for "Load into selected slot", which accepts .ROM
// and .E?? files) and decodes each streamed byte into an SDRAM destination
// through rom_loader_route.
// The write executor in Amstrad.sv performs the SDRAM write and reports each
// completed write back through write_done.
//
// It also owns the firmware-language map. A boot bundle longer than ten
// chunks carries French, Spanish and Danish OS/BASIC pairs, which
// rom_loader_route stores at pages 2..7 of each classic model bank. CPU
// reads of the lower ROM (page 0) and upper ROM 0 (page 0x100) are
// redirected to the selected language's pages when that language arrived
// complete and no other file has since been written over the page. Plus
// models never remap.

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
	// Every SDRAM write by the executor, including the bank-0 half of a
	// promoted write, with its destination.
	input             write_commit,
	input       [1:0] write_bank,
	input       [8:0] write_page,

	// Firmware language request (OSD) and the reset that applies it.
	input             reset_apply,
	input       [1:0] language_request,
	output reg  [1:0] firmware_language = 0, // 0 EN, 1 FR, 2 ES, 3 DA

	// CPU read remap. read_enable is low for Plus models and for accesses
	// that are not classic ROM/RAM reads (Dandanator).
	input             read_enable,
	input       [1:0] read_bank,
	input       [8:0] read_page,
	output      [8:0] read_page_mapped,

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

wire bundle_download = rom_download && ioctl_index == 8'd0;

// Language L arrived complete once the 464 BASIC page of its block (the last
// chunk of the block) has been written to its final byte.
reg   [3:0] language_loaded = 0; // bit 0 unused (English is always present)
// A non-bundle file written over the lower ROM or upper ROM 0 of a model
// takes precedence over the language pages until the next bundle load.
reg   [2:0] lower_written = 0;
reg   [2:0] basic_written = 0;

always @(posedge clk) begin
	if (reset_apply) firmware_language <= language_request;

	if (write_commit && write_bank != 2'd3) begin
		if (bundle_download) begin
			if (write_bank == 2'd2 && write_page[8:3] == 6'd0 && write_page[0] &&
			    write_page[2:1] != 2'd0 && write_last_byte)
				language_loaded[write_page[2:1]] <= 1'b1;
		end
		else if (rom_download) begin
			if (write_page == 9'h000) lower_written[write_bank] <= 1'b1;
			if (write_page == 9'h100) basic_written[write_bank] <= 1'b1;
		end
	end

	if (~old_download & ioctl_download & bundle_download) begin
		language_loaded <= 0;
		lower_written <= 0;
		basic_written <= 0;
	end
end

wire language_active = read_enable && read_bank != 2'd3 && firmware_language != 2'd0 &&
                       language_loaded[firmware_language];
wire remap_lower = language_active && read_page == 9'h000 && !lower_written[read_bank];
wire remap_basic = language_active && read_page == 9'h100 && !basic_written[read_bank];

assign read_page_mapped = remap_lower ? {6'd0, firmware_language, 1'b0} :
                          remap_basic ? {6'd0, firmware_language, 1'b1} :
                          read_page;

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
		if (ioctl_index[5:0] == 6'd9) begin
			// ROM downloads reset and apply the requested classic model.
			selected_bank <= menu_model;
			selected_slot <= menu_slot;
			selected_full <= 0;
			combo <= 0;
		end
		if (ioctl_index != 8'd0 && ioctl_index != 8'd9) begin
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
