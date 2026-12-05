// SPDX-License-Identifier: GPL-2.0-or-later
//
// Plus cartridge download front end. CPR is ioctl index 0x08 (Load Plus
// cartridge). A .CRO arrives on ioctl index 2 (Load ROM set) when Plus mode
// was high at the rising edge of that download; classic_rom_loader owns the
// same index otherwise. The latched mode is what both loaders use for the
// rest of the transfer, so a menu change in the middle cannot split it.
// The CRO walker requires RTYP and RPHY before RDT in each ROM. A single
// held byte bridges its stream to the SDRAM handshake; the memory service
// stages CRO writes until the entire RIFF is accepted. load_skipped
// accompanies a CRO commit whose first group had ROMs that the cartridge
// cannot hold, so the user can be told the load was partial.

module plus_cartridge_loader
(
	input             clk,
	input             reset,
	input             plus_mode,
	input             ioctl_download,
	input      [7:0]  ioctl_index,
	input             ioctl_wr,
	input      [24:0] ioctl_addr,
	input      [7:0]  ioctl_dout,
	output            download,
	output            ioctl_wait,

	output            load_begin,
	output            load_preserve,
	output            load_commit,
	output            load_abort,
	output            load_valid,
	output     [5:0]  load_page,
	output     [14:0] load_offset,
	output     [7:0]  load_data,
	input             load_ready,
	input             load_error,
	output     [7:0]  ignored_roms,
	output reg        load_skipped
);

// Sample Plus mode on the cycle ioctl_download rises. Later cycles, including
// a reset that re-arms cro_start, keep that sample. ioctl_download_d tracks
// through reset so the rise is the download's rise, not the reset's end.
reg        ioctl_download_d;
reg        rom_set_plus;
wire       rom_set_rise = ioctl_download && !ioctl_download_d && (ioctl_index == 8'd2);
wire       rom_set_as_cart = rom_set_rise ? plus_mode : rom_set_plus;
wire       cpr_download = ioctl_download && ioctl_index == 8'h08;
wire       cro_download = ioctl_download && (ioctl_index == 8'd2) && rom_set_as_cart;
assign download = cpr_download || cro_download;

reg cro_download_d;
wire cro_start = cro_download && !cro_download_d && !reset;
wire cro_selected = cro_download || cro_download_d;
reg cro_begin;
reg cro_commit;
reg cro_abort;
reg cro_valid;
reg cro_failed;
reg [4:0] cro_page;
reg [13:0] cro_offset;
reg [7:0] cro_data;
wire cro_wait = (cro_download && !cro_download_d) || cro_valid;

wire cpr_wait, cpr_begin, cpr_commit, cpr_abort, cpr_valid;
wire [5:0] cpr_page;
wire [14:0] cpr_offset;
wire [7:0] cpr_data;

assign ioctl_wait = cpr_wait || cro_wait;
assign load_begin = cpr_begin || cro_begin;
assign load_preserve = cro_begin;
// Terminal pulses can arrive after Main changes ioctl_index.
assign load_commit = cpr_commit || cro_commit;
assign load_abort = cpr_abort || cro_abort;
assign load_valid = cro_selected ? cro_valid : cpr_valid;
assign load_page = cro_selected ? {1'b0, cro_page} : cpr_page;
assign load_offset = cro_selected ? {1'b0, cro_offset} : cpr_offset;
assign load_data = cro_selected ? cro_data : cpr_data;

plus_cpr_parser cpr
(
	.clk(clk),
	.reset(reset),
	.cpr_download(cpr_download),
	.ioctl_wr(ioctl_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.ioctl_wait(cpr_wait),
	.load_begin(cpr_begin),
	.load_commit(cpr_commit),
	.load_abort(cpr_abort),
	.load_valid(cpr_valid),
	.load_page(cpr_page),
	.load_offset(cpr_offset),
	.load_data(cpr_data),
	.load_ready(load_ready && !cro_selected),
	.load_error(load_error && !cro_selected)
);

wire walk_data, walk_ok;
wire [4:0] walk_page;
wire [13:0] walk_offset;
wire walk_wr = ioctl_wr && !cro_wait && !cro_failed && !load_error && !reset;

classic_cro_parser #(.PLUS_CARTRIDGE(1'b1)) cro
(
	.clk(clk),
	.start(cro_start),
	.download(cro_download),
	.ioctl_wr(walk_wr),
	.ioctl_addr(ioctl_addr),
	.ioctl_dout(ioctl_dout),
	.data_valid(walk_data),
	.data_slot(walk_page),
	.data_offset(walk_offset),
	.ok(walk_ok),
	.placed_mask(),
	.ignored_roms(ignored_roms)
);

initial begin
	ioctl_download_d = 1'b0;
	rom_set_plus = 1'b0;
	cro_download_d = 1'b0;
	cro_begin = 1'b0;
	cro_commit = 1'b0;
	cro_abort = 1'b0;
	cro_valid = 1'b0;
	cro_failed = 1'b0;
	cro_page = 5'd0;
	cro_offset = 14'd0;
	cro_data = 8'd0;
	load_skipped = 1'b0;
end

always @(posedge clk) begin
	cro_begin <= cro_start;
	cro_commit <= 1'b0;
	cro_abort <= 1'b0;
	load_skipped <= 1'b0;
	ioctl_download_d <= ioctl_download;
	if (rom_set_rise) rom_set_plus <= plus_mode;
	if (reset) begin
		cro_download_d <= 1'b0;
		cro_valid <= 1'b0;
		cro_failed <= 1'b0;
	end
	else begin
		cro_download_d <= cro_download;
		if (load_ready || cro_start) cro_valid <= 1'b0;
		if (cro_start) cro_failed <= 1'b0;
		else if (cro_download_d && !cro_download) begin
			cro_valid <= 1'b0;
			if (walk_ok && !cro_valid && !cro_failed && !load_error) begin
				cro_commit <= 1'b1;
				load_skipped <= ignored_roms != 8'd0;
			end
			else cro_abort <= 1'b1;
		end
		else if (cro_download && load_error) begin
			cro_valid <= 1'b0;
			cro_failed <= 1'b1;
		end
		else if (walk_data && walk_wr) begin
			cro_valid <= 1'b1;
			cro_page <= walk_page;
			cro_offset <= walk_offset;
			cro_data <= ioctl_dout;
		end
	end
end

endmodule
