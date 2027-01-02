// SPDX-License-Identifier: GPL-2.0-or-later
//
// CPR and XPR stream directly. The shared CRO loader also serves legacy classic
// downloads, which must remain operational during cartridge reset.
module plus_cartridge_loader
(
	input             clk,
	input             reset,
	input             ioctl_download,
	input      [7:0]  ioctl_index,
	input             ioctl_wr,
	input      [26:0] ioctl_addr,
	input      [7:0]  ioctl_dout,
	input             classic_mode,
	output            set_active,
	output            set_write,
	input             set_done,
	output      [4:0] set_slot,
	output            set_commit,
	output     [17:0] set_mask,
	output      [7:0] set_ignored,
	output            set_skipped,
	output            download,
	output            ioctl_wait,

	output            load_begin,
	output            load_preserve,
	output      [4:0] load_group_count,
	output    [511:0] load_group_numbers,
	output    [303:0] load_group_masks,
	output            load_commit,
	output            load_abort,
	output            load_refused,
	output            load_refused_classic,
	output            load_refused_groups,
	output            load_valid,
	output     [8:0]  load_page,
	output     [13:0] load_offset,
	output     [7:0]  load_data,
	input             load_ready,
	output     [7:0]  ignored_roms,
	output            load_skipped
);

// F8 extensions CPR, CRO, XPR use indices 08, 48, 88. Keep the
// extension with the parser's registered begin pulse even on early EOF.
wire xpr = ioctl_index == 8'h88;
wire cpr_download = ioctl_download && (ioctl_index == 8'h08 || xpr);
reg xpr_d;
always @(posedge clk) xpr_d <= xpr;

wire cro_download, cro_wait, cro_begin, cro_commit, cro_abort, cro_refused, cro_valid;
wire [4:0] cro_page;
wire [13:0] cro_offset;
wire [7:0] cro_data;
wire cpr_wait, cpr_begin, cpr_commit, cpr_abort, cpr_valid;
wire [8:0] cpr_page;
wire [13:0] cpr_offset;
wire [7:0] cpr_data;

assign download = cpr_download || cro_download;
assign ioctl_wait = (!reset && cpr_wait) || cro_wait;
assign load_begin = cpr_begin || cro_begin;
assign load_preserve = cro_begin || (cpr_begin && xpr_d);
assign load_commit = cpr_commit || cro_commit;
assign load_abort = cpr_abort || cro_abort;
assign load_refused = cpr_abort || cro_refused;
assign load_valid = set_active ? cro_valid : cpr_valid;
assign load_page = set_active ? {4'd0, cro_page} : cpr_page;
assign load_offset = set_active ? cro_offset : cpr_offset;
assign load_data = set_active ? cro_data : cpr_data;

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
	.load_ready(load_ready && !set_active)
);

cro_loader cro (
	.clk(clk), .cart_reset(reset), .classic_mode(classic_mode),
	.ioctl_download(ioctl_download), .ioctl_index(ioctl_index),
	.ioctl_wr(ioctl_wr), .ioctl_addr(ioctl_addr), .ioctl_dout(ioctl_dout),
	.active(set_active), .cart_download(cro_download), .ioctl_wait(cro_wait),
	.set_write(set_write), .set_done(set_done), .set_slot(set_slot),
	.set_commit(set_commit), .set_mask(set_mask), .set_ignored(set_ignored),
	.set_skipped(set_skipped),
	.load_begin(cro_begin), .load_group_count(load_group_count),
	.load_group_numbers(load_group_numbers), .load_group_masks(load_group_masks),
	.load_commit(cro_commit), .load_abort(cro_abort), .load_refused(cro_refused),
	.load_refused_classic(load_refused_classic),
	.load_refused_groups(load_refused_groups), .load_valid(cro_valid),
	.load_page(cro_page), .load_offset(cro_offset), .load_data(cro_data),
	.load_ready(load_ready), .ignored_roms(ignored_roms), .load_skipped(load_skipped)
);

endmodule
