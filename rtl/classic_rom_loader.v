// SPDX-License-Identifier: GPL-2.0-or-later
//
// Classic firmware download front end.
//
// Owns the download-time state of ROM-like ioctl transfers (the .eXX page
// parsed from the file extension, the .eZ0 combined-image flag and the
// model and slot latched for "Load into slot", which accepts .ROM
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
// The main-menu CRO download (index 0x48) streams to the classic and Plus
// parsers concurrently. First-group GTGT selects a family, with a mixed
// hint following the running machine. Without a usable hint, BANKABLE
// (including a ROM without RTYP) selects the cartridge path. Plus machines
// refuse classic sets through the cartridge notice and keep their cartridge.
// A published cartridge can select 6128+ while Plus model is Off.
//
// Classic ROMs stage in the inactive slot in bank 0 (pages 0x80 or 0x60
// plus slot 0 lower, 1..16 upper 0..15, 17 Multiface 2). Switching the
// active slot on commit keeps both the map and ROM data of the old set
// intact when the cartridge path wins.
//
// Legacy index 2 bypasses routing. It still supports cold-boot replay,
// following the saved classic model until status[0] clears, with no popup.

module classic_rom_loader
(
	input             clk,

	input             ioctl_download,
	input       [7:0] ioctl_index,
	input      [15:0] ioctl_file_ext,  // last two extension characters
	input      [26:0] ioctl_addr,
	input             ioctl_wr,
	input       [7:0] ioctl_dout,
	input             cold_boot_hold,  // status[0]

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
	// presence map). The running family also resolves a mixed GTGT hint.
	input             classic_mode,
	output     [15:0] rom_set_upper,
	output      [7:0] rom_set_ignored, // ROMs of the last set's first group not placed
	output reg        rom_set_skipped, // commit that left some ROMs unplaced
	output            cro_use_cart,
	output            cro_use_rom_set,
	output            cro_needs_classic, // routed to the classic path on a Plus machine

	output            rom_download,
	output            addr_valid,
	output      [1:0] initial_bank,
	output      [8:0] dest_a_hi,
	output     [13:0] dest_a_lo,
	output            promote
);

localparam [7:0] ROM_SET_INDEX = 8'd2; // legacy MGL
localparam [7:0] CRO_INDEX = 8'h48;    // F8,CPRCRO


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

wire        rom_set_download = ioctl_download &&
                               (ioctl_index == ROM_SET_INDEX || ioctl_index == CRO_INDEX);
reg         old_rom_set_download;
reg         legacy_rom_set;
wire        rom_set_start = !old_rom_set_download && rom_set_download;
wire        rom_set_finish = old_rom_set_download && !rom_set_download;
reg         rom_set_primary;
wire  [3:0] active_set_region = rom_set_primary ? 4'h4 : 4'h3;
wire  [3:0] staging_set_region = rom_set_primary ? 4'h3 : 4'h4;
wire        rom_set_data;
wire  [4:0] rom_set_slot;
wire [13:0] rom_set_offset;
wire        rom_set_ok;
wire        rom_set_groups_skipped;
wire  [3:0] unused_group_count;
wire [255:0] unused_group_numbers;
wire [151:0] unused_group_masks;
wire  [1:0] first_group_families;
wire        first_group_bankable;
wire [17:0] rom_set_placed;

assign cro_use_cart = |first_group_families ?
                      (first_group_families[1] && (!first_group_families[0] || !classic_mode)) :
                      first_group_bankable;
// A content-routed set commits only when it parsed completely. The second
// staging slot keeps the active set, so a broken file is refused (the
// cartridge loader raises the notice) and the active set stays in place.
assign cro_use_rom_set = !cro_use_cart && classic_mode && rom_set_ok;
assign cro_needs_classic = !cro_use_cart && !classic_mode;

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
	.ignored_roms(rom_set_ignored),
	.groups_skipped(rom_set_groups_skipped),
	.group_count(unused_group_count),
	.group_numbers(unused_group_numbers),
	.group_masks(unused_group_masks),
	.first_group_families(first_group_families),
	.first_group_bankable(first_group_bankable)
);

assign rom_download = (ioctl_download && route_active) || rom_set_download;
// The legacy page decoder takes a 25-bit file offset. Reject an
// out-of-range transfer before it can wrap into the bundle or slot 0.
assign addr_valid   = (ioctl_addr[26:25] == 0) && (rom_set_download ? rom_set_data : route_valid);
assign initial_bank = rom_set_download ? 2'd0 : route_bank;
assign dest_a_hi    = rom_set_download ? {staging_set_region, rom_set_slot} : route_a_hi;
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
	rom_set_primary = 0;
	legacy_rom_set = 0;
	old_rom_set_download = 0;
	rom_set_model = 0;
	rom_set_follow = 0;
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
	old_rom_set_download <= rom_set_download;
	if (rom_set_start) begin
		legacy_rom_set <= ioctl_index == ROM_SET_INDEX;
		// Keep the legacy withdrawal rule. An undecided main-menu CRO
		// leaves the old set visible until the classic path wins.
		if (ioctl_index == ROM_SET_INDEX) rom_set_mask <= 0;
	end
	if (rom_set_finish && (legacy_rom_set || cro_use_rom_set)) begin
		rom_set_mask <= rom_set_ok ? rom_set_placed : 18'd0;
		if (rom_set_ok) rom_set_primary <= !rom_set_primary;
		rom_set_model <= menu_model;
		rom_set_follow <= cold_boot_hold;
		rom_set_skipped <= rom_set_ok && (rom_set_groups_skipped || rom_set_ignored != 8'd0) && !cold_boot_hold;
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

assign read_page_mapped = rom_set_hit ? {active_set_region, read_slot[4:0]} :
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
	if (~old_download & ioctl_download & rom_download & ~rom_set_download) begin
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
assign rom_set_upper = (classic_mode && read_bank == rom_set_model) ? rom_set_mask[16:1] : 16'd0;

endmodule
