// SPDX-License-Identifier: GPL-2.0-or-later
//
// One ROM at a time. The walker owns the descriptor until the last write
// retires. GTGT can follow every ROM, so both images may need staging.
// Only the winning destination publishes at EOF.
module cro_loader (
	input             clk,
	input             cart_reset,
	input             classic_mode,
	input             ioctl_download,
	input       [7:0] ioctl_index,
	input             ioctl_wr,
	input      [26:0] ioctl_addr,
	input       [7:0] ioctl_dout,
	output            ioctl_wait,
	output            active,
	output            cart_download,

	// A classic byte is a single issue pulse. The boot writer reports
	// completion later. Both destinations share the offset and data.
	output            set_write,
	input             set_done,
	output      [4:0] set_slot,
	output            set_commit,
	output reg [17:0] set_mask,
	output reg  [7:0] set_ignored,
	output            set_skipped,

	output reg        load_begin,
	output      [4:0] load_group_count,
	output    [511:0] load_group_numbers,
	output    [303:0] load_group_masks,
	output            load_commit,
	output            load_abort,
	output            load_refused,
	output            load_refused_classic,
	output            load_refused_groups,
	output            load_valid,
	output      [4:0] load_page,
	output reg [13:0] load_offset,
	output reg  [7:0] load_data,
	input             load_ready,
	output reg  [7:0] ignored_roms,
	output            load_skipped
);

// Main can change the index on stop. Keep the original reset domain
// until all writes finish. Legacy index 2 runs *under* machine reset.
// A USER reset cancels a shared transfer until stop, releasing HPS wait
// even when the reset cartridge service can no longer acknowledge.
localparam IDLE = 2'd0, LEGACY = 2'd1, SHARED = 2'd2, CANCELLED = 2'd3;
reg [1:0] session;
initial begin
	session = IDLE;
	load_begin = 0;
end
wire legacy = ioctl_index == 8'd2;
wire start = session == IDLE && ioctl_download && (legacy || ioctl_index == 8'h48);
wire live = session == SHARED && !cart_reset;
wire running = session == LEGACY || live;
wire rom_valid, rom_ready;
wire finish = running && !ioctl_download && !rom_valid;
assign active = start || session != IDLE;
assign cart_download = start ? !legacy : session == SHARED || session == CANCELLED;
assign ioctl_wait = (start && (legacy || !cart_reset)) || (running && rom_valid);

always @(posedge clk) begin
	load_begin <= start && !legacy && !cart_reset;
	if (start) session <= legacy ? LEGACY : cart_reset ? CANCELLED : SHARED;
	else if (!ioctl_download && (!running || !rom_valid)) session <= IDLE;
	else if (session == SHARED && cart_reset) session <= CANCELLED;
end

wire payload_wr, complete, group_start, groups_skipped, duplicate_group;
wire [13:0] offset;
wire [31:0] rom_type, rom_log, rom_phy;
wire [14:0] size;
wire has_phy, has_data, repeated;
wire [1:0] families;
wire first = load_group_count == 1;
reg bankable;

// Integration guide §§3.4 and 3.6. Only the first group decides which
// family to use. Later groups are opaque to the classic interface.
wire use_cart = live && (|families ? families[1] && (!families[0] || !classic_mode) : bankable);
cro_walker walker (
	.clk(clk), .start(start), .more_groups(use_cart),
	.wr(running && ioctl_download && ioctl_wr), .addr(ioctl_addr), .data(ioctl_dout),
	.payload_wr(payload_wr), .offset(offset), .rom_valid(rom_valid), .rom_ready(rom_ready),
	.rom_type(rom_type), .rom_log(rom_log), .rom_phy(rom_phy),
	.has_phy(has_phy), .has_data(has_data), .size(size), .repeated(repeated),
	.complete(complete), .families(families), .group_start(group_start),
	.groups_skipped(groups_skipped), .group_count(load_group_count),
	.group_numbers(load_group_numbers), .group_masks(load_group_masks),
	.duplicate_group(duplicate_group)
);

// Classic placement. The first usable ROM for each slot wins.
localparam LOW = 0, HIGH = 1, BANKABLE = 2, MF2 = 3;
assign set_slot = rom_type == MF2 ? 5'd17 :
                  rom_type == HIGH ? {1'b0, rom_log[3:0]} + 5'd1 : 5'd0;
wire classic_slot = rom_type == LOW || (rom_type == HIGH && rom_log < 16) || rom_type == MF2;
wire classic_size = size == 16384 || (rom_type == MF2 && size == 8192);
wire to_set = first && classic_slot && classic_size && !set_mask[set_slot];

// Cartridge placement. An invalid cartridge can still be a valid classic
// set. Keep walking to collect the remaining ROMs and any late target.
reg [31:0] pages;
reg cart_error;
assign load_page = rom_phy[4:0];
wire omit = rom_type == MF2 || (rom_type == HIGH && rom_phy > 31);
wire bad_rom = repeated || !has_data || size > 16384 || rom_type > MF2 ||
               (rom_type != MF2 && !has_phy) ||
               (!omit && (rom_phy > 31 || pages[load_page]));
wire to_cart = live && !cart_error && !bad_rom && !omit;

always @(posedge clk) begin
	if (start) begin
		set_mask <= 0;
		set_ignored <= 0;
		ignored_roms <= 0;
		bankable <= 0;
		cart_error <= 0;
	end else if (group_start) begin
		pages <= 0;
	end else if (rom_valid && rom_ready) begin
		if (first && rom_type == BANKABLE) bankable <= 1;
		if (to_set) set_mask[set_slot] <= 1;
		else if (first && !(&set_ignored)) set_ignored <= set_ignored + 1'b1;
		if (bad_rom) cart_error <= 1;
		if (to_cart) pages[load_page] <= 1;
		if (omit && !(&ignored_roms)) ignored_roms <= ignored_roms + 1'b1;
	end
end

// Synchronous staging RAM. Reading and filling are mutually
// exclusive. A read cycle between bytes also rearms cartridge load_valid.
reg [7:0] buffer [0:16383];
always @(posedge clk) begin
	if (payload_wr) buffer[offset] <= ioctl_dout;
	else load_data <= buffer[load_offset];
end

localparam READ = 2'd0, ISSUE = 2'd1, BOOT = 2'd2, CART = 2'd3;
reg [1:0] state;
assign set_write = running && state == ISSUE;
assign load_valid = live && state == CART;
wire skip = size == 0 || !(to_set || to_cart);
wire byte_done = (state == BOOT && set_done && !to_cart) || (state == CART && load_ready);
wire last = {1'b0, load_offset} + 1'b1 == size;
assign rom_ready = running && (skip || (byte_done && last));

always @(posedge clk) begin
	if (start || !running || rom_ready) begin
		state <= READ;
		load_offset <= 0;
	end else if (rom_valid) begin
		case (state)
			READ:  state <= to_set ? ISSUE : CART;
			ISSUE: state <= BOOT;
			BOOT:  if (set_done) state <= to_cart ? CART : READ;
			CART:  if (load_ready) state <= READ;
		endcase
		if (byte_done) load_offset <= load_offset + 1'b1;
	end
end

assign set_commit = finish && complete && !use_cart && (session == LEGACY || classic_mode);
assign set_skipped = set_commit && (groups_skipped || |set_ignored);
wire cart_valid = finish && use_cart && complete && bankable && !cart_error && !duplicate_group;
assign load_commit = cart_valid && !groups_skipped;
assign load_skipped = load_commit && |ignored_roms;
assign load_abort = finish && live && !load_commit;
assign load_refused = load_abort && !set_commit;
// A truncated stream cannot establish that this is a classic set.
assign load_refused_classic = load_refused && complete && !use_cart && !classic_mode;
// Only the cartridge path walks past the first group up to the 16-group limit.
assign load_refused_groups = cart_valid && groups_skipped;

endmodule
