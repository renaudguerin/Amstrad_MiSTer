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
//
// "Load ROM set" (ioctl index 2) streams a .cro file through
// classic_cro_parser. Its ROMs are staged bank-neutrally in bank 0 at pages
// 0x80 + slot (slot 0 lower, 1..16 upper 0..15, 17 Multiface 2), and become
// visible only when the whole first group parsed cleanly: CPU reads of
// those slots by the bound model are then redirected to the staging pages.
// Staging is bank-neutral because Main reloads a remembered ROM set at core
// start before it sends the saved options; while status[0] holds that cold
// boot, the bound model follows the menu model until the hold ends.
//
// The same index is a Plus cartridge download when plus_mode is high on the
// rising edge of ioctl_download. That sample is held for the transfer. While
// it is set, this loader leaves the classic ROM set and its slot map as they
// are, and rom_set_skipped stays low. A classic commit that placed the set
// and skipped some ROMs pulses rom_set_skipped for one cycle, except during
// the cold-boot replay.

module classic_rom_loader
(
	input             clk,

	input             ioctl_download,
	input       [7:0] ioctl_index,
	input      [15:0] ioctl_file_ext,  // last two extension characters
	input      [24:0] ioctl_addr,
	input             ioctl_wr,
	input       [7:0] ioctl_dout,
	input             cold_boot_hold,  // status[0]
	input             plus_mode,       // sampled when an index-2 download starts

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
	output reg  [1:0] firmware_language, // 0 EN, 1 FR, 2 ES, 3 DA

	// CPU read remap. read_enable is low for Plus models and for accesses
	// that are not classic ROM/RAM reads (Dandanator).
	input             read_enable,
	input       [1:0] read_bank,
	input       [8:0] read_page,
	output      [8:0] read_page_mapped,
	output      [1:0] read_bank_mapped,
	// Upper ROMs 0..15 the ROM set supplies to read_bank (for the MMU's
	// presence map); map_enable is low for Plus models.
	input             map_enable,
	output     [15:0] rom_set_upper,
	output      [7:0] rom_set_ignored, // ROMs of the last set's first group not placed
	output reg        rom_set_skipped, // classic commit that left some ROMs unplaced

	output            rom_download,
	output            addr_valid,
	output      [1:0] initial_bank,
	output      [8:0] dest_a_hi,
	output     [13:0] dest_a_lo,
	output            promote
);

localparam [7:0] ROM_SET_INDEX = 8'd2; // FC2,CRO
localparam [8:0] ROM_SET_PAGE  = 9'h080;


// B10-3: page/combo have a single sequential driver (the always block
// below); rom_loader_route reads page combinationally and never writes it.
reg   [8:0] page;
reg         combo;
reg   [1:0] selected_bank;
reg   [4:0] selected_slot;
reg         selected_full;
reg         old_download;

wire        route_active;
wire        route_valid;
wire  [1:0] route_bank;
wire  [8:0] route_a_hi;
wire        route_promote;

rom_loader_route rom_loader_route
(
	.ioctl_index(ioctl_index),
	.ioctl_addr(ioctl_addr[24:14]),
	.page(page),
	.selected_bank(selected_bank),
	.selected_slot(selected_slot),
	.selected_full(selected_full),
	.rom_active(route_active),
	.addr_valid(route_valid),
	.initial_bank(route_bank),
	.dest_a_hi(route_a_hi),
	.promote_bank0_to_bank1(route_promote)
);

// Live plus_mode on the rising cycle, the registered sample afterwards.
// A stale rom_set_plus must not decide the cycle the download starts.
reg         rom_set_plus;
wire        rom_set_rise = ~old_download & ioctl_download & (ioctl_index == ROM_SET_INDEX);
wire        rom_set_as_cart = rom_set_rise ? plus_mode : rom_set_plus;
wire        rom_set_download = ioctl_download && (ioctl_index == ROM_SET_INDEX) && !rom_set_as_cart;
wire        rom_set_start = ~old_download & rom_set_download;
wire        rom_set_data;
wire  [4:0] rom_set_slot;
wire [13:0] rom_set_offset;
wire        rom_set_ok;
wire [17:0] rom_set_placed;

classic_cro_parser classic_cro_parser
(
	.clk(clk),
	.start(rom_set_start),
	.download(rom_set_download),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.data_valid(rom_set_data),
	.data_slot(rom_set_slot),
	.data_offset(rom_set_offset),
	.ok(rom_set_ok),
	.placed_mask(rom_set_placed),
	.ignored_roms(rom_set_ignored)
);

assign rom_download = (ioctl_download && route_active) || rom_set_download;
assign addr_valid   = rom_set_download ? rom_set_data : route_valid;
assign initial_bank = rom_set_download ? 2'd0 : route_bank;
assign dest_a_hi    = rom_set_download ? ROM_SET_PAGE + {4'd0, rom_set_slot} : route_a_hi;
assign dest_a_lo    = rom_set_download ? rom_set_offset : ioctl_addr[13:0];
assign promote      = !rom_set_download && route_promote;

wire bundle_download = rom_download && ioctl_index == 8'd0;

// Language L arrived complete once the 464 BASIC page of its block (the last
// chunk of the block) has been written to its final byte.
reg   [3:0] language_loaded; // bit 0 unused (English is always present)
// A non-bundle file written over the lower ROM or upper ROM 0 of a model
// takes precedence over the language pages until the next bundle load.
reg   [2:0] lower_written;
reg   [2:0] basic_written;

// Committed ROM set: slots it supplies and the classic model it is bound to.
reg  [17:0] rom_set_mask;
reg   [1:0] rom_set_model;
reg         rom_set_follow;

initial begin
	firmware_language = 0;
	page = 0;
	combo = 0;
	selected_bank = 0;
	selected_slot = 0;
	selected_full = 0;
	old_download = 0;
	language_loaded = 0;
	lower_written = 0;
	basic_written = 0;
	rom_set_mask = 0;
	rom_set_model = 0;
	rom_set_follow = 0;
	rom_set_plus = 0;
	rom_set_skipped = 0;
end

// Classic slot of a page: lower ROM, upper 0..15 or Multiface 2.
function [5:0] page_slot; // {valid, slot}
	input [8:0] pg;
	begin
		if (pg == 9'h000)                 page_slot = {1'b1, 5'd0};
		else if (pg[8:4] == 5'b1_0000)    page_slot = {1'b1, 1'b0, pg[3:0]} + 6'd1;
		else if (pg == 9'h0ff)            page_slot = {1'b1, 5'd17};
		else                                page_slot = 6'd0;
	end
endfunction

wire  [5:0] write_slot = page_slot(write_page);
wire  [5:0] read_slot  = page_slot(read_page);

always @(posedge clk) begin
	if (reset_apply) firmware_language <= language_request;
	rom_set_skipped <= 1'b0;
	if (rom_set_rise) rom_set_plus <= plus_mode;

	if (write_commit && write_bank != 2'd3) begin
		if (bundle_download) begin
			if (write_bank == 2'd2 && write_page[8:3] == 6'd0 && write_page[0] &&
			    write_page[2:1] != 2'd0 && write_last_byte)
				language_loaded[write_page[2:1]] <= 1'b1;
		end
		else if (rom_download && !rom_set_download) begin
			if (write_page == 9'h000) lower_written[write_bank] <= 1'b1;
			if (write_page == 9'h100) basic_written[write_bank] <= 1'b1;
			// A ROM loaded into a slot afterwards replaces the set's ROM.
			// While the binding follows the cold-boot menu model,
			// rom_set_model copies menu_model every cycle, so Main's
			// boot*.eXX loads (sent after the saved options) compare
			// against the saved model.
			if (write_bank == rom_set_model && write_slot[5])
				rom_set_mask[write_slot[4:0]] <= 1'b0;
		end
	end

	if (rom_set_follow) begin
		rom_set_model <= menu_model;
		rom_set_follow <= cold_boot_hold;
	end
	// The staging pages are rewritten from the start of a ROM set download,
	// so the previous set is withdrawn then; only a clean parse commits.
	if (rom_set_start) rom_set_mask <= 0;
	if (old_download & ~ioctl_download & (ioctl_index == ROM_SET_INDEX) & ~rom_set_plus) begin
		rom_set_mask <= rom_set_ok ? rom_set_placed : 18'd0;
		rom_set_model <= menu_model;
		rom_set_follow <= cold_boot_hold;
		// Silent during the cold-boot replay: Main sends it before the saved
		// model, so a remembered Plus CRO would report its cartridge ROMs as
		// skipped at every start.
		rom_set_skipped <= rom_set_ok && (rom_set_ignored != 8'd0) && !cold_boot_hold;
	end

	if (~old_download & ioctl_download & bundle_download) begin
		language_loaded <= 0;
		lower_written <= 0;
		basic_written <= 0;
	end
end

wire rom_set_hit = read_enable && read_bank == rom_set_model && read_slot[5] &&
                   rom_set_mask[read_slot[4:0]];

wire language_active = read_enable && read_bank != 2'd3 && firmware_language != 2'd0 &&
                       language_loaded[firmware_language];
wire remap_lower = language_active && read_page == 9'h000 && !lower_written[read_bank];
wire remap_basic = language_active && read_page == 9'h100 && !basic_written[read_bank];

assign read_page_mapped = rom_set_hit ? ROM_SET_PAGE + {4'd0, read_slot[4:0]} :
                          remap_lower ? {6'd0, firmware_language, 1'b0} :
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

assign read_bank_mapped = rom_set_hit ? 2'd0 : read_bank;
assign rom_set_upper = (map_enable && read_bank == rom_set_model) ? rom_set_mask[16:1] : 16'd0;

endmodule
